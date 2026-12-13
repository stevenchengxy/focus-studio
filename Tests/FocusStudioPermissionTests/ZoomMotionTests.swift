import FocusStudioCore
import CoreGraphics
import Foundation

/// Camera-motion guarantees behind the "Cinematic" curve, envelope blending,
/// eased pans and click chaining. Everything here is pure timing math shared
/// by preview and export, so a failure would be visible in both.
func zoomMotionFailures() -> [String] {
    var failures = zoomFocusPointEditFailures()
    func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { failures.append(message) }
    }

    // --- Curve shape ---------------------------------------------------------
    for style in ScreenAnimationStyle.allCases {
        let entering = stride(from: 0.0, through: 1.0, by: 0.002).map {
            TimelineMath.transitionAmount($0, style: style, isEntering: true)
        }
        expect(abs(entering.first! - 0) < 1e-9 && abs(entering.last! - 1) < 1e-9,
               "\(style) entering curve must run exactly from 0 to 1")
        expect(zip(entering, entering.dropFirst()).allSatisfy { $0 <= $1 + 1e-12 },
               "\(style) entering curve must be monotonic")
    }
    let cinematicStart = TimelineMath.cinematicEase(0.002)
    let cinematicLate = TimelineMath.cinematicEase(0.998)
    expect(cinematicStart < 1e-4 && 1 - cinematicLate < 1e-4,
           "cinematic ease must start and end with zero velocity (\(cinematicStart), \(cinematicLate))")
    let sampleStep = 1.0 / 240
    let normalizedSteps = (0..<240).map { index in
        let t = Double(index) * sampleStep
        return (TimelineMath.cinematicEase(t + sampleStep) - TimelineMath.cinematicEase(t)) / sampleStep
    }
    expect((0.49...0.55).contains(TimelineMath.cinematicEase(0.5)) && normalizedSteps.max()! <= 1.61,
           "the cinematic move spreads its travel across the shot without an early speed peak")
    expect(normalizedSteps.first! < 0.001 && normalizedSteps.last! < 0.001,
           "the camera must accelerate from and decelerate to rest")
    let cinematicOut = TimelineMath.transitionAmount(0.5, style: .cinematic, isEntering: false)
    expect(cinematicOut < 0.5, "cinematic zoom-out uses the mirrored distance curve")

    var settings = ProjectSettings()
    expect(settings.screenAnimation == .cinematic, "new projects default to the Cinematic curve")
    expect(settings.resolvedZoomChainGap == ProjectSettings.defaultZoomChainGap,
           "missing chain gap resolves to the default")
    settings.zoomChainGap = 99
    expect(settings.resolvedZoomChainGap == ProjectSettings.maximumZoomChainGap, "chain gap is clamped")
    settings.zoomChainGap = nil

    // --- Per-segment camera moves ------------------------------------------
    let presetZoom = ZoomSegment(
        start: 1, end: 4, targetX: 0.75, targetY: 0.4, scale: 1.8,
        kind: .manual, zoomEaseIn: 0.8, zoomEaseOut: 0.5,
        motionPreset: .tiltReveal
    )
    let classic = ZoomSegment(
        start: presetZoom.start, end: presetZoom.end,
        targetX: presetZoom.targetX, targetY: presetZoom.targetY,
        scale: presetZoom.scale, kind: .manual,
        zoomEaseIn: presetZoom.zoomEaseIn, zoomEaseOut: presetZoom.zoomEaseOut
    )
    let tiltStart = TimelineMath.zoomState(at: 1, segments: [presetZoom], settings: settings)
    let tiltMid = TimelineMath.zoomState(at: 1.4, segments: [presetZoom], settings: settings)
    let tiltSettled = TimelineMath.zoomState(at: 1.8, segments: [presetZoom], settings: settings)
    expect(abs(tiltStart.rotationRadians) < 1e-9 && abs(tiltSettled.rotationRadians) < 1e-9
           && abs(tiltMid.rotationRadians) > 0.02,
           "tilt reveal starts and settles level, with its angle confined to entry")
    let ordinary = TimelineMath.zoomState(at: 1.4, segments: [classic], settings: settings)
    expect(ordinary.rotationRadians == 0 && ordinary.offsetX == 0 && ordinary.offsetY == 0,
           "classic keeps the existing zoom path with no added camera pose")

    var slide = presetZoom
    slide.motionPreset = .slideFocus
    let slideMid = TimelineMath.zoomState(at: 1.4, segments: [slide], settings: settings)
    let slideSettled = TimelineMath.zoomState(at: 2, segments: [slide], settings: settings)
    expect(abs(slideMid.offsetX) > 0.02 && slideMid.rotationRadians == 0
           && abs(slideSettled.offsetX) < 1e-9,
           "slide focus travels laterally on entry and rests at the selected focus")

    var drift = presetZoom
    drift.motionPreset = .softDrift
    let driftMid = TimelineMath.zoomState(at: 2.4, segments: [drift], settings: settings)
    expect(abs(driftMid.offsetX) > 0.005
           && abs(TimelineMath.zoomState(at: 1.8, segments: [drift], settings: settings).offsetX) < 1e-9
           && abs(TimelineMath.zoomState(at: 3.5, segments: [drift], settings: settings).offsetX) < 1e-9,
           "soft drift only moves during the readable hold, then returns to rest")
    var instantDrift = drift
    instantDrift.isInstant = true
    let instantState = TimelineMath.zoomState(at: 2.4, segments: [instantDrift], settings: settings)
    expect(instantState.rotationRadians == 0 && instantState.offsetX == 0 && instantState.offsetY == 0,
           "instant zooms must not retain an authored camera move")

    let camera = ZoomFrameTransform(state: tiltMid, width: 1920, height: 1080)
    let inverse = camera.affineTransform.inverted()
    for x in [0.0, 1920.0] {
        for y in [0.0, 1080.0] {
            let source = CGPoint(x: x, y: y).applying(inverse)
            expect(source.x >= -0.001 && source.x <= 1920.001
                   && source.y >= -0.001 && source.y <= 1080.001,
                   "tilt's overscan must cover every output corner without exposed edges")
        }
    }
    let hotspot = camera.mappedPoint(x: 0.75, y: 0.4)
    let transformedHotspot = CGPoint(x: 0.75 * 1920, y: 0.6 * 1080)
        .applying(camera.affineTransform)
    expect(abs(hotspot.x - transformedHotspot.x / 1920) < 1e-9
           && abs(hotspot.y - (1 - transformedHotspot.y / 1080)) < 1e-9,
           "the recorded cursor hotspot and click ring use the footage matrix")
    let classicCamera = ZoomFrameTransform(state: ordinary, width: 1920, height: 1080)
    expect(abs(classicCamera.effectiveScale - ordinary.scale) < 1e-9,
           "classic adds no overscan or surprise magnification")
    // A tilted, zoomed-in ultrawide frame crops more vertical ground than a
    // square frame. Its actual matrix must still contain a tracked corner.
    for x in [0.025, 0.975] {
        for y in [0.025, 0.975] {
            let pointer = CGPoint(x: x, y: y)
            var edge = tiltMid
            edge.scale = 2.35
            let half = 0.5 / edge.scale
            edge.centerX = x.clamped(to: half...(1 - half))
            edge.centerY = y.clamped(to: half...(1 - half))
            for size in [(2560.0, 1080.0), (1080.0, 1920.0)] {
                let protected = ZoomFrameTransform(state: edge, width: size.0, height: size.1, keepingVisible: pointer)
                let mapped = protected.mappedPoint(x: x, y: y)
                expect((0.029...0.971).contains(mapped.x) && (0.029...0.971).contains(mapped.y),
                       "the camera preset keeps the visible corner hotspot inside the actual rotated frame")
                let central = ZoomFrameTransform(state: edge, width: size.0, height: size.1,
                                                 keepingVisible: CGPoint(x: edge.centerX, y: edge.centerY))
                expect(central.affineTransform == ZoomFrameTransform(state: edge, width: size.0, height: size.1).affineTransform,
                       "a safely framed pointer preserves the exact authored tilt")
            }
        }
    }
    // A pointer wobbling less than one source pixel across a panning frame's
    // edge used to toggle an entire slide or tilt. Measure a fixed feature in
    // the footage so this bounds actual camera travel, not pointer travel.
    let frameWidth = 1920.0, frameHeight = 1080.0
    for pose in [
        ZoomState(scale: 2, centerX: 0.53, centerY: 0.51, offsetX: 0.05, offsetY: 0.01),
        ZoomState(scale: 2, centerX: 0.53, centerY: 0.51, rotationRadians: 0.052, offsetX: 0.016, offsetY: -0.012)
    ] {
        let rightEdge = pose.centerX + 0.5 / pose.scale
        func camera(_ x: Double) -> ZoomFrameTransform {
            ZoomFrameTransform(state: pose, width: frameWidth, height: frameHeight,
                               keepingVisible: CGPoint(x: x, y: pose.centerY))
        }
        let inside = camera(rightEdge - 0.0002).mappedPoint(x: pose.centerX, y: pose.centerY)
        let outside = camera(rightEdge + 0.0002).mappedPoint(x: pose.centerX, y: pose.centerY)
        expect(hypot((outside.x - inside.x) * frameWidth, (outside.y - inside.y) * frameHeight) < 1,
               "a subpixel pointer movement across the level frame edge must not snap the footage")
        let authored = ZoomFrameTransform(state: pose, width: frameWidth, height: frameHeight)
        expect(camera(pose.centerX + 0.01).affineTransform == authored.affineTransform,
               "a safely framed moving pointer must keep the exact authored pose")
        let leftEdge = pose.centerX - 0.5 / pose.scale
        expect(camera(leftEdge - 0.0002).affineTransform == authored.affineTransform,
               "a preset that brings an outside pointer back into view must keep its full pose")
    }
    if let encoded = try? JSONEncoder().encode(presetZoom),
       var legacy = (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any] {
        legacy.removeValue(forKey: "motionPreset")
        if let oldData = try? JSONSerialization.data(withJSONObject: legacy),
           let decoded = try? JSONDecoder().decode(ZoomSegment.self, from: oldData) {
            expect(decoded.motionPreset == .classic,
                   "projects saved before camera presets decode with the original look")
        } else {
            failures.append("old project zoom could not be decoded")
        }
        expect((try? JSONDecoder().decode(ZoomSegment.self, from: encoded))?.motionPreset == .tiltReveal,
               "authored motion preset survives project JSON roundtrip")
    } else {
        failures.append("authored motion preset could not be encoded")
    }

    // --- Eased pan without a constraint kink --------------------------------
    settings.zoomScale = 2
    settings.zoomEaseIn = 0.5
    settings.zoomEaseOut = 0.5
    let single = [ZoomSegment(start: 1, end: 3, targetX: 0.8, targetY: 0.2, scale: 2)]
    let step = 0.0025
    let panSamples = stride(from: 1.0, through: 1.5, by: step).map {
        TimelineMath.zoomState(at: $0, segments: single, settings: settings)
    }
    let firstDifferences = zip(panSamples, panSamples.dropFirst()).map { $1.centerX - $0.centerX }
    let secondDifferences = zip(firstDifferences, firstDifferences.dropFirst()).map { abs($1 - $0) }
    let maxVelocity = firstDifferences.map(abs).max() ?? 0
    let maxJerk = secondDifferences.max() ?? 0
    expect(maxVelocity > 0, "the camera must pan toward the click during the ease-in")
    expect(maxJerk < 0.35 * maxVelocity,
           "pan velocity must change gradually; a kink appeared (jerk \(maxJerk) vs velocity \(maxVelocity))")
    expect(firstDifferences.allSatisfy { $0 >= -1e-12 }, "the pan must not reverse")
    let settled = TimelineMath.zoomState(at: 2, segments: single, settings: settings)
    expect(abs(settled.centerX - 0.75) < 1e-9 && abs(settled.centerY - 0.25) < 1e-9,
           "a settled zoom sits on the clamped focus point")
    expect(abs(panSamples.first!.centerX - 0.5) < 1e-9, "the pan starts from the overview centre")

    // --- Overlap blending has no dip or kink ---------------------------------
    // Partial overlap: the first cue lets go while the second is still arriving.
    let overlapping = [
        ZoomSegment(start: 0, end: 2, targetX: 0.3, targetY: 0.5, scale: 2),
        ZoomSegment(start: 1.6, end: 3.5, targetX: 0.6, targetY: 0.5, scale: 2),
    ]
    let crossSamples = stride(from: 1.4, through: 2.2, by: step).map {
        TimelineMath.zoomState(at: $0, segments: overlapping, settings: settings)
    }
    expect(crossSamples.allSatisfy { abs($0.scale - 2) < 1e-9 },
           "even a short automatic overlap should pan at the held zoom, without a second entrance")

    let manualAccent = ZoomSegment(start: 2.65, end: 2.9, targetX: 0.7, targetY: 0.4,
                                   scale: 2.4, kind: .manual, isInstant: true)
    let mixed = overlapping + [manualAccent]
    let beforeAccent = TimelineMath.zoomState(at: 1.8, segments: mixed, settings: settings)
    let withoutAccent = TimelineMath.zoomState(at: 1.8, segments: overlapping, settings: settings)
    expect(abs(beforeAccent.scale - withoutAccent.scale) < 1e-9 &&
           abs(beforeAccent.centerX - withoutAccent.centerX) < 1e-9,
           "adding a later manual accent must not change earlier automatic handoffs")
    expect(abs(TimelineMath.zoomState(at: manualAccent.start, segments: mixed, settings: settings).scale - 2.4) < 1e-9,
           "an authored instant accent takes over on its first frame")

    // New targets can arrive before the first zoom has finished. The group must
    // keep the original entrance pace instead of accelerating with each click.
    let burst = [
        ZoomSegment(start: 0, end: 2.2, targetX: 0.35, targetY: 0.5, scale: 2),
        ZoomSegment(start: 0.12, end: 2.4, targetX: 0.45, targetY: 0.5, scale: 2),
        ZoomSegment(start: 0.24, end: 3, targetX: 0.65, targetY: 0.5, scale: 2),
    ]
    let entranceError = (0...120).map { frame in
        let time = Double(frame) / 240
        let single = TimelineMath.zoomState(at: time, segments: [burst[0]], settings: settings)
        let chain = TimelineMath.zoomState(at: time, segments: burst, settings: settings)
        return abs(single.scale - chain.scale)
    }.max() ?? 0
    expect(entranceError < 1e-9, "rapid clicks must not accelerate the original zoom-in")
    let seamTime = overlapping[0].end
    let beforeSeam = TimelineMath.zoomState(at: seamTime - 0.000001, segments: overlapping, settings: settings)
    let afterSeam = TimelineMath.zoomState(at: seamTime + 0.000001, segments: overlapping, settings: settings)
    expect(abs(afterSeam.centerX - beforeSeam.centerX) < 0.00001,
           "the end of an older cue must not snap a partially completed pan forward")

    // Chained overlap (what generateZoomSegments produces): committed throughout.
    let chainedOverlap = [
        ZoomSegment(start: 0, end: 2.6, targetX: 0.3, targetY: 0.5, scale: 2),
        ZoomSegment(start: 1.6, end: 3.5, targetX: 0.6, targetY: 0.5, scale: 2),
    ]
    let committed = stride(from: 1.0, through: 3.0, by: step).map {
        TimelineMath.zoomState(at: $0, segments: chainedOverlap, settings: settings).scale
    }.min() ?? 0
    expect(committed >= 2 - 1e-9, "a chained handoff must hold full scale from first cue to second (min \(committed))")
    let scaleDifferences = zip(crossSamples, crossSamples.dropFirst()).map { $1.scale - $0.scale }
    let scaleJerk = zip(scaleDifferences, scaleDifferences.dropFirst()).map { abs($1 - $0) }.max() ?? 0
    let scaleVelocity = scaleDifferences.map(abs).max() ?? 0
    expect(scaleJerk < 0.35 * max(scaleVelocity, 1e-6),
           "scale must stay smooth across a handoff (jerk \(scaleJerk) vs velocity \(scaleVelocity))")
    let centers = crossSamples.map(\.centerX)
    expect(zip(centers, centers.dropFirst()).allSatisfy { $1 >= $0 - 1e-9 },
           "the handoff pan must move monotonically toward the newer click")
    expect(abs(crossSamples.last!.centerX - 0.6) < 1e-6, "the newer click owns the settled focus")

    // The third click is closer than the second but still ahead of the
    // moving camera. Carry velocity into the new pan without sliding past
    // the closer target, stopping abruptly, or starting up again.
    for (style, target) in [(ScreenAnimationStyle.cinematic, 0.53), (.smooth, 0.52), (.gentle, 0.52)] {
        var pacing = ProjectSettings()
        pacing.screenAnimation = style
        for horizontal in [true, false] {
            let clicks = [(1.0, 0.3), (2.6, 0.7), (3.2, target)].map { time, position in
                ClickEvent(time: time, x: horizontal ? position : 0.5,
                           y: horizontal ? 0.5 : 1 - position, button: .left)
            }
            let shot = TimelineMath.generateZoomSegments(from: clicks, duration: 10, settings: pacing)
            let takeover = clicks[2].time - pacing.zoomLeadIn
            let positions = (-1...300).map { tick -> Double in
                let state = TimelineMath.zoomState(at: takeover + Double(tick) / 240, segments: shot, settings: pacing)
                return horizontal ? state.centerX : 1 - state.centerY
            }
            let steps = zip(positions, positions.dropFirst()).map { $1 - $0 }
            expect(steps[0] > 0 && abs(steps[1] - steps[0]) < steps[0] * 0.02,
                   "a closer click must inherit the moving camera's velocity")
            expect(steps.allSatisfy { $0 >= -1e-10 } && abs(positions.last! - target) < 1e-9,
                   "a closer click ahead of the camera must not cause a reverse pan")
            expect(zip(steps, steps.dropFirst()).allSatisfy { $1 <= $0 + 1e-9 && $0 - $1 < steps[0] * 0.16 },
                   "braking into a nearby target must slow down smoothly and stay settled")
        }
    }

    // --- Click chaining ------------------------------------------------------
    var chainSettings = ProjectSettings()
    chainSettings.zoomScale = 1.75
    chainSettings.zoomLeadIn = 0.1
    chainSettings.zoomEaseIn = 0.42
    chainSettings.zoomHold = 0.9
    chainSettings.zoomEaseOut = 0.52
    let clicks = [
        ClickEvent(time: 1, x: 0.3, y: 0.5, button: .left),
        ClickEvent(time: 2.9, x: 0.5, y: 0.5, button: .left),
    ]
    let chained = TimelineMath.generateZoomSegments(from: clicks, duration: 10, settings: chainSettings)
    expect(chained.count == 1, "nearby clicks within the chain gap should share a timeline block")
    if chained.count == 1 {
        expect(abs(chained[0].end - (2.8 + 0.42 + 0.9 + 0.52)) < 1e-9,
               "the last action gets the configured hold before the single exit")
        expect(abs((chained[0].automaticSource?.originalEnd ?? -1) - chained[0].end) < 1e-9,
               "chaining records the extended end for regeneration")
        let handoff = TimelineMath.zoomState(at: 2.8, segments: chained, settings: chainSettings)
        expect(handoff.scale > 1.7, "the camera stays zoomed while the next click takes over (\(handoff.scale))")
        let panned = stride(from: 2.8, through: 3.25, by: step).map {
            TimelineMath.zoomState(at: $0, segments: chained, settings: chainSettings).centerX
        }
        expect(zip(panned, panned.dropFirst()).allSatisfy { $1 >= $0 - 1e-9 } && panned.last! > panned.first! + 0.15,
               "chained cues pan smoothly to the new focus")
    }
    var noChain = chainSettings
    noChain.zoomChainGap = 0
    let separate = TimelineMath.generateZoomSegments(from: clicks, duration: 10, settings: noChain)
    expect(separate.count == 2 && abs(separate[0].end - 2.74) < 1e-9,
           "a zero chain gap restores independent cues")
    let farClicks = [
        ClickEvent(time: 1, x: 0.1, y: 0.1, button: .left),
        ClickEvent(time: 2.9, x: 0.9, y: 0.9, button: .left),
    ]
    let far = TimelineMath.generateZoomSegments(from: farClicks, duration: 10, settings: chainSettings)
    expect(far.count == 2 && abs(far[0].end - 2.74) < 1e-9,
           "distant clicks are not chained so the pan never races across the frame")

    // --- Event ordering and focus ownership ----------------------------------
    let rapidClicks = [
        ClickEvent(time: 1, x: 0.2, y: 0.5, button: .left),
        ClickEvent(time: 1.2, x: 0.8, y: 0.5, button: .left),
    ]
    let rapid = TimelineMath.generateZoomSegments(from: rapidClicks, duration: 8, settings: settings)
    expect(rapid.count == 1 && rapid.first?.automaticSource?.focusPoints?.first?.x == 0.8,
           "a distant second click should add a pan inside the zoom")
    expect(TimelineMath.zoomState(at: 2.1, segments: rapid, settings: settings).centerX > 0.68,
           "the camera reaches the second target even when no pointer samples exist")
    expect(rapid.first?.targetX == 0.2, "the first click's target must not be retroactively rewritten")
    expect(TimelineMath.zoomState(at: 1.05, segments: rapid, settings: settings).centerX < 0.5,
           "before the second lead-in, camera movement must still point toward the first click")
    expect(Set(rapid.flatMap { $0.automaticSource?.clickIDs ?? [] }) == Set(rapidClicks.map(\.id)),
           "rapid-click grouping must retain exact source-event ownership")

    let run = (0..<12).map { index in
        ClickEvent(time: 1 + 0.2 * Double(index), x: index < 6 ? 0.3 : 0.65, y: 0.5, button: .left)
    }
    var grouped = RecordingProject(title: "Click run", sourceVideoPath: "synthetic.mp4", duration: 12,
        sourceWidth: 960, sourceHeight: 540, clickEvents: run, settings: chainSettings)
    TimelineMath.regenerateAutomaticZoomSegments(in: &grouped)
    expect(grouped.zoomSegments.count == 1 && grouped.zoomSegments.first?.automaticSource?.focusPoints?.count == 1,
           "repeated hits on each of two controls require just one pan")
    TimelineMath.setAutomaticZoomTiming(in: &grouped, hold: 1.2)
    let retimed = grouped
    TimelineMath.setAutomaticZoomTiming(in: &grouped, hold: 1.2)
    let expectedEnd = 3.1 + chainSettings.zoomEaseIn + 1.2 + chainSettings.zoomEaseOut
    let actualEnd = grouped.zoomSegments.first?.end ?? 0
    expect(grouped == retimed && abs(actualEnd - expectedEnd) < 1e-8,
           "retiming a run preserves the last repeated click and is idempotent")
    let cutRun = TimelineMath.generateZoomSegments(from: run, duration: 12, settings: chainSettings, discontinuities: [2.15])
    expect(cutRun.count == 2 && cutRun[0].end == 2.15 && cutRun[1].start == 2.15,
           "an edit inside the lead-in splits the run at the cut")
    var legacyRun = grouped
    legacyRun.zoomSegments = run.flatMap {
        TimelineMath.generateZoomSegments(from: [$0], duration: 12, settings: chainSettings)
    }
    var styledRun = legacyRun
    styledRun.zoomSegments[6].zoomFollowSpeed = 0.25
    TimelineMath.regenerateAutomaticZoomSegments(in: &styledRun)
    expect(styledRun.zoomSegments.count == 3 && styledRun.zoomSegments[1].zoomFollowSpeed == 0.25
           && styledRun.zoomSegments[1].automaticSource?.clickIDs == [run[6].id],
           "a legacy speed override stays local when nearby clicks regroup")
    TimelineMath.applyRelaxedZoomPacing(in: &legacyRun)
    expect(legacyRun.zoomSegments.count == 1 && legacyRun.zoomSegments.first?.automaticSource?.clickIDs == run.map(\.id),
           "explicit pacing can consolidate saved automatic blocks without regenerating removed clicks")

    let jitterClicks = [
        ClickEvent(time: 1, x: 0.4, y: 0.5, button: .left),
        ClickEvent(time: 1.2, x: 0.415, y: 0.51, button: .left),
    ]
    let jitter = TimelineMath.generateZoomSegments(from: jitterClicks, duration: 8, settings: settings)
    expect(jitter.count == 1 && jitter[0].targetX == 0.4 && jitter[0].targetY == 0.5,
           "a same-control double click should extend one stable focus, not chase pointer jitter")
    var legacyJitter = RecordingProject(title: "Old moving anchor", sourceVideoPath: "synthetic.mp4", duration: 8,
        sourceWidth: 960, sourceHeight: 540, clickEvents: jitterClicks, zoomSegments: jitter, settings: settings)
    let jitterID = legacyJitter.zoomSegments[0].id
    legacyJitter.zoomSegments[0].targetX = jitterClicks[1].x
    legacyJitter.zoomSegments[0].targetY = jitterClicks[1].y
    legacyJitter.zoomSegments[0].scale = 2.3
    legacyJitter.zoomSegments[0].isEnabled = false
    legacyJitter.zoomSegments[0].motionPreset = .tiltReveal
    TimelineMath.regenerateAutomaticZoomSegments(in: &legacyJitter)
    expect(legacyJitter.zoomSegments.count == 1 && legacyJitter.zoomSegments[0].id == jitterID
           && legacyJitter.zoomSegments[0].scale == 2.3 && !legacyJitter.zoomSegments[0].isEnabled
           && legacyJitter.zoomSegments[0].motionPreset == .tiltReveal,
           "regenerating an older moving-anchor cue must keep source-matched IDs, custom scale, motion and disabled state")

    let partialOverlap = TimelineMath.generateZoomSegments(from: [
        ClickEvent(time: 1, x: 0.3, y: 0.5, button: .left),
        ClickEvent(time: 2.35, x: 0.5, y: 0.5, button: .left),
    ], duration: 8, settings: chainSettings)
    let overlapMinimum = stride(from: 1.5, through: 2.8, by: 0.01).map {
        TimelineMath.zoomState(at: $0, segments: partialOverlap, settings: chainSettings).scale
    }.min() ?? 0
    expect(overlapMinimum >= chainSettings.zoomScale - 1e-9,
           "nearby partially overlapping clicks should stay committed instead of pulsing between cues")

    let differentScales = [
        ZoomSegment(start: 0, end: 4, targetX: 0.3, targetY: 0.5, scale: 2.4),
        ZoomSegment(start: 1, end: 5, targetX: 0.6, targetY: 0.5, scale: 1.4),
    ]
    expect(abs(TimelineMath.zoomState(at: 2, segments: differentScales, settings: settings).scale - 1.4) < 1e-9,
           "a settled newer cue must reach its own scale even while an older cue overlaps")
    let early = TimelineMath.generateZoomSegments(from: [
        ClickEvent(time: 0.02, x: 0.2, y: 0.5, button: .left),
        ClickEvent(time: 0.04, x: 0.8, y: 0.5, button: .left),
    ], duration: 8, settings: settings)
    expect(TimelineMath.zoomState(at: 0.6, segments: early, settings: settings).centerX > 0.7,
           "cues whose lead-in is clamped to zero must be ordered by captured event time, not random generated UUID")

    let typed = stride(from: 0.8, through: 5.8, by: 0.2).map { TypingActivity(time: $0, x: 0.3, y: 0.65) }
    let interruptedClicks = [
        ClickEvent(time: 0.7, x: 0.3, y: 0.65, button: .left),
        ClickEvent(time: 2.5, x: 0.75, y: 0.3, button: .left),
    ]
    let resumedTyping = TimelineMath.generateZoomSegments(from: interruptedClicks, duration: 10, settings: settings, typingActivity: typed)
    expect(resumedTyping.count == 3, "typing that resumes after a different-target click needs a new chronological focus cue")
    let resumed = TimelineMath.zoomState(at: 3.2, segments: resumedTyping, settings: settings)
    expect(abs(resumed.centerX - 0.3) < 1e-9 && abs(resumed.scale - settings.zoomScale) < 1e-9,
           "resumed typing must reclaim input focus promptly instead of waiting for the intervening click to expire")
    expect(resumedTyping.flatMap { $0.automaticSource?.typingActivity ?? [] }.count == typed.count
           && Set(resumedTyping.flatMap { $0.automaticSource?.typingActivity ?? [] }) == Set(typed),
           "chronological typing handoffs must retain every metadata sample exactly once")
    let whileTyping = TimelineMath.generateZoomSegments(from: [
        interruptedClicks[0], ClickEvent(time: 2.5, x: 0.31, y: 0.65, button: .left),
    ], duration: 10, settings: settings, typingActivity: typed)
    expect(whileTyping.count == 1 && abs(whileTyping[0].end - (typed.last!.time + settings.resolvedTypingZoom.idleDelay + settings.zoomEaseOut)) < 1e-9,
           "a click inside the same input must not shorten an ongoing long typing hold")

    let switchedAway = TimelineMath.generateZoomSegments(from: [ClickEvent(time: 2.1, x: 0.75, y: 0.3, button: .left)], duration: 8, settings: settings,
        typingActivity: [TypingActivity(time: 1, x: 0.3, y: 0.65), TypingActivity(time: 2, x: 0.3, y: 0.65)])
    let newerEnd = switchedAway.last?.end ?? 0
    expect(TimelineMath.zoomState(at: newerEnd + 0.01, segments: switchedAway, settings: settings).scale == 1,
           "an older input hold must not spring back after a newer focus cue has finished")

    let edgeTyping = TimelineMath.generateZoomSegments(from: [], duration: 50, settings: settings,
        typingActivity: stride(from: 1.0, through: 40.0, by: 0.1).map { TypingActivity(time: $0, x: 0.98, y: 0.99) })
    expect(edgeTyping.count == 1, "long uninterrupted typing should remain one editable hold")
    let edge = TimelineMath.zoomState(at: 35, segments: edgeTyping, settings: settings)
    expect(abs(edge.scale - settings.zoomScale) < 1e-9
           && edge.centerX + 0.5 / edge.scale <= 1.000_000_1
           && edge.centerY + 0.5 / edge.scale <= 1.000_000_1,
           "long typing near source edges must stay zoomed without exposing outside the source")
    var authored = RecordingProject(title: "Manual motion ownership fixture", sourceVideoPath: "synthetic.mp4", duration: 10, sourceWidth: 960, sourceHeight: 540,
        clickEvents: interruptedClicks, typingActivity: typed, zoomSegments: resumedTyping, settings: settings)
    authored.zoomSegments = authored.zoomSegments.map {
        ZoomTiming.applying(.move(min(8, $0.start + 0.5)), to: $0, projectDuration: 10, settings: settings)
    }
    let preserved = authored.zoomSegments
    authored.settings.zoomHold = 3
    authored.settings.typingZoom = TypingZoomSettings(idleDelay: 0.4)
    TimelineMath.regenerateAutomaticZoomSegments(in: &authored)
    expect(Set(authored.zoomSegments) == Set(preserved),
           "global regeneration after new handoff grouping must preserve all manual blocks and suppress all their source events")
    var malformed = settings
    malformed.zoomLeadIn = .nan
    malformed.zoomHold = -.infinity
    malformed.zoomEaseIn = .infinity
    malformed.zoomEaseOut = .nan
    malformed.zoomScale = .nan
    let sanitized = TimelineMath.generateZoomSegments(from: rapidClicks, duration: 8, settings: malformed, typingActivity: typed)
    expect(!sanitized.isEmpty && sanitized.allSatisfy { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start && $0.scale.isFinite },
           "malformed timing settings must not create NaN or empty camera intervals")

    // --- Readable hold and explicit pacing ------------------------------------
    let defaults = ProjectSettings()
    let pacedClicks = [ClickEvent(time: 1, x: 0.5, y: 0.5, button: .left)]
    let defaultZooms = TimelineMath.generateZoomSegments(from: pacedClicks, duration: 10, settings: defaults)
    let defaultTiming = ZoomTiming.resolve(defaultZooms[0], settings: defaults)
    expect(abs(defaultTiming.easeIn - 0.95) < 1e-9 && abs(defaultTiming.hold - 1.6) < 1e-9
           && abs(defaultTiming.easeOut - 1.10) < 1e-9,
           "new clicks get a 0.95 s entrance, a 1.6 s readable hold and a 1.1 s exit")
    let edgeClicks = [0.02, 9.8].map { ClickEvent(time: $0, x: 0.5, y: 0.5, button: .left) }
    let edgeZooms = TimelineMath.generateZoomSegments(from: edgeClicks, duration: 10, settings: defaults)
    expect(abs(ZoomTiming.resolve(edgeZooms[0], settings: defaults).hold - defaults.zoomHold) < 1e-9,
           "a lead-in clipped at zero does not consume any full-zoom hold")
    let tailTiming = ZoomTiming.resolve(edgeZooms[1], settings: defaults)
    expect(tailTiming.hold > 0 && tailTiming.easeIn > 0 && tailTiming.easeOut > 0 && tailTiming.end <= 10,
           "a final click fits a readable three-phase zoom within the remaining footage")
    let tailClick = ClickEvent(time: 9.98, x: 0.2, y: 0.5, button: .left)
    let tail = TimelineMath.generateZoomSegments(from: [tailClick], duration: 10, settings: defaults)
    let shortFrames = (0...12).map {
        TimelineMath.zoomState(at: 9.8 + Double($0) / 60, segments: tail, settings: defaults)
    }
    expect(tail.first?.scale == defaults.zoomScale && tail.first?.automaticSource?.clickIDs == [tailClick.id]
           && shortFrames.allSatisfy { $0.scale < 1.02 && abs($0.centerX - 0.5) < 0.01 },
           "a click in the final few frames stays editable without a full magnification flash")
    let shortManual = ZoomTiming.applying(.move(9.88), to: tail[0], projectDuration: 10, settings: defaults)
    expect(TimelineMath.zoomState(at: 9.94, segments: [shortManual], settings: defaults).scale == defaults.zoomScale,
           "an explicitly timed short manual zoom still plays at the chosen scale")
    let lastGroup = TimelineMath.generateZoomSegments(
        from: [.init(time: 7, x: 0.7, y: 0.5, button: .left), tailClick], duration: 10, settings: defaults)
    expect(lastGroup.count == 1 && TimelineMath.zoomState(at: 8.5, segments: lastGroup, settings: defaults).scale == defaults.zoomScale,
           "a late pivot cannot weaken the full zoom of a longer click group")
    let trace = InteractionTrace(sessionID: UUID(), source: .execution, events: [
        .init(sequence: 0, time: 1, kind: .click, x: 0.3, y: 0.5),
        .init(sequence: 1, time: 2, kind: .discontinuity),
        .init(sequence: 2, time: 2.1, kind: .move, x: 0.9, y: 0.5)
    ])
    var navigation = RecordingProject(title: "Navigation", sourceVideoPath: "synthetic.mp4", duration: 9,
        sourceWidth: 960, sourceHeight: 540, interactionTrace: trace, editCutTimes: [4], settings: defaults)
    TimelineMath.regenerateAutomaticZoomSegments(in: &navigation)
    expect(TimelineMath.zoomTimingLimit(for: navigation.zoomSegments[0], in: navigation) == 2,
           "a trace boundary before an edit cut limits the inspector's speed edit")
    var continuous = navigation
    continuous.interactionTrace?.events.remove(at: 1)
    expect(TimelineMath.zoomTimingLimit(for: navigation.zoomSegments[0], in: continuous) == 4,
           "an uninterrupted cursor trace still respects the next video cut")
    continuous.interactionTrace?.events[1].geometryGeneration = 1
    expect(TimelineMath.zoomTimingLimit(for: navigation.zoomSegments[0], in: continuous) == 2.1,
           "a changed capture geometry also limits zoom timing edits")
    TimelineMath.setAutomaticZoomTiming(in: &navigation, hold: 2)
    expect(navigation.zoomSegments[0].end <= 2
           && TimelineMath.zoomState(at: 2.5, segments: navigation.zoomSegments, settings: navigation.settings).scale == 1,
           "changing automatic hold cannot carry the previous page's focus through a navigation")

    var legacySettings = ProjectSettings()
    legacySettings.zoomEaseIn = 0.42
    legacySettings.zoomHold = 0.9
    legacySettings.zoomEaseOut = 0.52
    let oldAutomatic = ZoomSegment(start: 1, end: 2.52, targetX: 0.5, targetY: 0.5, scale: 1.75)
    let manual = ZoomSegment(start: 5, end: 5.5, targetX: 0.7, targetY: 0.4, scale: 2.3,
                             kind: .manual, zoomEaseIn: 0.4, motionPreset: .tiltReveal)
    var pacingProject = RecordingProject(title: "Explicit pacing", sourceVideoPath: "synthetic.mp4", duration: 10,
        sourceWidth: 960, sourceHeight: 540, zoomSegments: [oldAutomatic, manual], settings: legacySettings)
    let manualTiming = ZoomTiming.resolve(manual, settings: legacySettings)
    TimelineMath.setAutomaticZoomTiming(in: &pacingProject, easeIn: 0.8)
    expect(abs(ZoomTiming.resolve(pacingProject.zoomSegments[0], settings: pacingProject.settings).hold - 0.58) < 1e-9,
           "global incoming speed preserves a saved project's actual hold")
    TimelineMath.setAutomaticZoomTiming(in: &pacingProject, hold: 1.4)
    expect(abs(ZoomTiming.resolve(pacingProject.zoomSegments[0], settings: pacingProject.settings).hold - 1.4) < 1e-9,
           "an explicit global hold is full-zoom time, not a delta from legacy click timing")
    TimelineMath.applyRelaxedZoomPacing(in: &pacingProject)
    let updatedManual = pacingProject.zoomSegments[1]
    expect(ZoomTiming.resolve(updatedManual, settings: pacingProject.settings) == manualTiming
           && updatedManual.id == manual.id && updatedManual.start == manual.start && updatedManual.end == manual.end
           && updatedManual.scale == manual.scale && updatedManual.motionPreset == manual.motionPreset
           && updatedManual.zoomEaseIn == manual.zoomEaseIn,
           "explicit relaxed pacing preserves manual geometry, styling, overrides and inherited effective timing")
    let once = pacingProject
    TimelineMath.applyRelaxedZoomPacing(in: &pacingProject)
    expect(pacingProject == once, "applying the same relaxed pacing twice is idempotent")
    var cutProject = RecordingProject(title: "Cut boundary", sourceVideoPath: "synthetic.mp4", duration: 10,
        sourceWidth: 960, sourceHeight: 540, editCutTimes: [2], zoomSegments: [oldAutomatic], settings: legacySettings)
    TimelineMath.applyRelaxedZoomPacing(in: &cutProject)
    expect(abs(cutProject.zoomSegments[0].end - 2) < 1e-9
           && ZoomTiming.resolve(cutProject.zoomSegments[0], settings: cutProject.settings).hold > 0,
           "explicit pacing stays inside the shot and retains a hold at a close edit boundary")
    TimelineMath.setAutomaticZoomTiming(in: &cutProject, easeIn: 0.9)
    let tailOnce = cutProject
    TimelineMath.setAutomaticZoomTiming(in: &cutProject, easeIn: 0.9)
    expect(cutProject == tailOnce, "repeating an incoming-only edit at a cut cannot shrink the other phases")
    TimelineMath.setAutomaticZoomTiming(in: &cutProject, hold: 3)
    let holdOnce = cutProject
    TimelineMath.setAutomaticZoomTiming(in: &cutProject, hold: 3)
    expect(cutProject == holdOnce, "repeating a hold-only edit at a cut is idempotent")
    var handoffProject = RecordingProject(title: "Short handoff", sourceVideoPath: "synthetic.mp4", duration: 10,
        sourceWidth: 960, sourceHeight: 540,
        zoomSegments: [ZoomSegment(start: 1, end: 2, targetX: 0.3, targetY: 0.5, scale: 1.75, zoomEaseIn: 0.7),
                       ZoomSegment(start: 1.05, end: 2.57, targetX: 0.7, targetY: 0.5, scale: 1.75)], settings: legacySettings)
    TimelineMath.setAutomaticZoomTiming(in: &handoffProject, easeOut: 0.8)
    let handoffOnce = handoffProject
    TimelineMath.setAutomaticZoomTiming(in: &handoffProject, easeOut: 0.8)
    expect(handoffProject == handoffOnce,
           "repeating a speed edit during a truncated focus handoff preserves the declared transitions")
    expect(handoffProject.zoomSegments[0].end <= handoffProject.zoomSegments[1].end,
           "an earlier automatic focus cannot reappear after its successor ends")
    var disabledSuccessor = RecordingProject(title: "Disabled focus", sourceVideoPath: "synthetic.mp4", duration: 10,
        sourceWidth: 960, sourceHeight: 540,
        zoomSegments: [oldAutomatic, ZoomSegment(start: 1.05, end: 2.57, targetX: 0.7, targetY: 0.5, scale: 1.75)],
        settings: legacySettings)
    disabledSuccessor.zoomSegments[1].isEnabled = false
    TimelineMath.applyRelaxedZoomPacing(in: &disabledSuccessor)
    let enabledTiming = ZoomTiming.resolve(disabledSuccessor.zoomSegments[0], settings: disabledSuccessor.settings)
    expect(abs(enabledTiming.end - (1 + defaults.zoomEaseIn + defaults.zoomHold + defaults.zoomEaseOut)) < 1e-9 && abs(enabledTiming.hold - defaults.zoomHold) < 1e-9,
           "a disabled successor cannot truncate the enabled cue's readable hold")
    var typingProject = RecordingProject(title: "Typing hold", sourceVideoPath: "synthetic.mp4", duration: 10,
        sourceWidth: 960, sourceHeight: 540, typingActivity: [TypingActivity(time: 2, x: 0.5, y: 0.5)],
        zoomSegments: [ZoomSegment(start: 1, end: 8, targetX: 0.5, targetY: 0.5, scale: 1.75)], settings: legacySettings)
    let typingHold = ZoomTiming.resolve(typingProject.zoomSegments[0], settings: legacySettings).hold
    TimelineMath.applyRelaxedZoomPacing(in: &typingProject)
    expect(abs(ZoomTiming.resolve(typingProject.zoomSegments[0], settings: typingProject.settings).hold - typingHold) < 1e-9,
           "the relaxed preset never shortens a longer typing hold")
    if let data = try? JSONEncoder().encode(RecordingProject(title: "Saved timings", sourceVideoPath: "synthetic.mp4",
        duration: 10, sourceWidth: 960, sourceHeight: 540, zoomSegments: [oldAutomatic], settings: legacySettings)),
       let decoded = try? JSONDecoder().decode(RecordingProject.self, from: data) {
        expect(decoded.settings == legacySettings && decoded.zoomSegments == [oldAutomatic]
               && abs(ZoomTiming.resolve(decoded.zoomSegments[0], settings: decoded.settings).hold - 0.58) < 1e-9,
               "loading a saved project never silently adopts the new pace")
    } else { failures.append("saved timing fixture must decode") }

    // --- Compatibility --------------------------------------------------------
    // A project saved by 1.1.x has every legacy key but no chain gap and a
    // "smooth" curve. Round-trip through JSON to build that exact document.
    do {
        var legacyObject = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(ProjectSettings()), options: []
        ) as? [String: Any] ?? [:]
        legacyObject["screenAnimation"] = "smooth"
        legacyObject.removeValue(forKey: "zoomChainGap")
        let legacy = try JSONSerialization.data(withJSONObject: legacyObject)
        let decoded = try JSONDecoder().decode(ProjectSettings.self, from: legacy)
        expect(decoded.screenAnimation == .smooth && decoded.zoomChainGap == nil
               && decoded.resolvedZoomChainGap == ProjectSettings.defaultZoomChainGap,
               "older projects keep their saved curve and gain the default chain gap lazily")
    } catch {
        failures.append("older project settings must still decode: \(error)")
    }
    return failures + retainedZoomMotionFailures()
}
