import FocusStudioCore
import Foundation

/// The camera and the pointer share a presentation clock. Test their combined
/// position, since a smooth offset alone can hide a jump in the final shot.
func cursorPanFailures() -> [String] {
    var failures: [String] = []
    func expect(_ condition: Bool, _ message: String) {
        if !condition { failures.append("cursor pan: " + message) }
    }
    var settings = ProjectSettings()
    settings.zoomEaseIn = 0.3
    settings.zoomEaseOut = 0.3
    let shot = ZoomSegment(start: 0, end: 5, targetX: 0.5, targetY: 0.5, scale: 2)
    func track(_ path: [CursorSample], cue: ZoomSegment) -> [CursorFollow.Sample] {
        CursorFollow.offsets(duration: 5, segments: [cue], settings: settings, cursor: path,
                             strength: settings.resolvedZoomFollowsCursor)
    }

    // Move to a control inside the old quiet zone, pause and reverse.
    // Neither leg needs a press. Both axes must begin while still in motion.
    let path = (0...300).map { i -> CursorSample in
        let time = Double(i) / 60
        let out = ((time - 0.5) / 0.65).clamped(to: 0...1)
        let back = ((time - 2) / 0.65).clamped(to: 0...1)
        let travel = 0.12 * (out - 2 * back)
        return .init(time: time, x: 0.5 + travel, y: 0.5 - travel, isDragging: false)
    }
    for cursor in [path, CursorMotion.smoothedPath(samples: path, clicks: [], sigma: 0.085)] {
        let result = track(cursor, cue: shot)
        func dx(_ time: Double) -> Double { CursorFollow.offset(at: time, samples: result).dx }
        expect(dx(1.1) > 0.01 && dx(1.9) > 0.05, "an uninterrupted move should start panning before arrival")
        expect(dx(2.5) < dx(2) - 0.01 && dx(3.5) < -0.05, "a reversal should follow without a click")
        expect(result.allSatisfy { abs($0.dx + $0.dy) < 1e-9 }, "matching axes must stay in sync")
        let travel = result.filter { (0.5...3.5).contains($0.time) }
        expect(travel.allSatisfy { frame in
            let pointer = TimelineMath.cursorPosition(at: frame.time, samples: cursor)!
            return abs(pointer.x - 0.5 - frame.dx) < 0.21
        }, "the pointer stays inside the 2× shot during both legs")
    }

    // A later click catches up with an existing pan. Exercise both a moving
    // and a settled camera, including an edge where the source clamps focus.
    for destination in [0.29, 0.62, 0.88] {
        let cursor = path.map { sample -> CursorSample in
            let progress = ((sample.time - 0.5) / 0.65).clamped(to: 0...1)
            return .init(time: sample.time, x: 0.5 + (destination - 0.5) * progress, y: 0.5)
        }
        for start in [0.9, 1.2, 2.0] {
            var cue = shot
            var source = ZoomAutomaticSource(start: 0, targetX: 0.5, targetY: 0.5)
            source.focusPoints = [.init(offset: start, x: destination, y: 0.5)]
            cue.automaticSource = source
            let centres = track(cursor, cue: cue).filter { (0.5...4).contains($0.time) }.map { frame in
                TimelineMath.zoomState(at: frame.time, segments: [cue], settings: settings).centerX + frame.dx
            }
            let side = destination < 0.5 ? -1.0 : 1.0
            expect(zip(centres, centres.dropFirst()).allSatisfy { ($1 - $0) * side >= -1e-8 },
                   "focus at \(start)s must not rewind or overshoot an existing pan to \(destination)")
            expect(abs(centres.last! - destination.clamped(to: 0.25...0.75)) < 1e-6,
                   "a later focus should settle exactly at its reachable destination")
        }
    }
    // While the second click's focus is still easing in, move again without
    // clicking. The earlier focus must not drag the image the wrong way or
    // wait until the handoff ends to start a second pan.
    for (clicked, hovered) in [(0.80, 0.35), (0.44, 0.65)] {
        for mirror in [false, true] {
            func x(_ value: Double) -> Double { mirror ? 1 - value : value }
            let defaults = ProjectSettings()
            let clicks = [ClickEvent(time: 0.1, x: x(0.2), y: 0.5, button: .left),
                          ClickEvent(time: 1.45, x: x(clicked), y: 0.5, button: .left)]
            let cues = TimelineMath.generateZoomSegments(from: clicks, duration: 6, settings: defaults)
            let raw = (0...480).map { i -> CursorSample in
                let time = Double(i) / 120
                let approach = ((time - 1.2) / 0.25).clamped(to: 0...1)
                let exit = ((time - 1.55) / 0.30).clamped(to: 0...1)
                let p = 0.2 + (clicked - 0.2) * approach + (hovered - clicked) * exit
                return .init(time: time, x: x(p), y: 0.5, isDragging: false)
            }
            let cursor = CursorMotion.smoothedPath(samples: raw, clicks: clicks, sigma: 0.085)
            let follow = CursorFollow.offsets(duration: 6, segments: cues, settings: defaults,
                                              cursor: cursor, strength: defaults.resolvedZoomFollowsCursor)
            func center(_ t: Double) -> Double {
                let base = TimelineMath.zoomState(at: t, segments: cues, settings: defaults)
                return x(base.centerX + CursorFollow.offset(at: t, samples: follow).dx)
            }
            expect(abs(center(2.3) - hovered) < 0.10, "follow the unclicked destination during a focus handoff")
            expect(abs(center(2.5) - center(3.3)) < 0.02, "no second pan after a hover has settled")
        }
    }
    // Fast strokes can cover as much distance per tick as an isolated sample
    // jump. Exercise the delivered pointer and lens together, including exit.
    func sweep(from start: Double, to end: Double, duration: Double, scale: Double,
               click: Bool = false, smooth: Bool = true) -> [Double] {
        var settings = ProjectSettings()
        settings.zoomScale = scale
        var clicks = [ClickEvent(time: 0.1, x: start, y: 0.5, button: .left)]
        if click { clicks.append(ClickEvent(time: 1.1 + duration, x: end, y: 0.5, button: .left)) }
        let cues = TimelineMath.generateZoomSegments(from: clicks, duration: 6, settings: settings)
        let raw = (0...720).map { i -> CursorSample in
            let time = Double(i) / 120
            let u = ((time - 1.1) / duration).clamped(to: 0...1)
            return .init(time: time, x: start + (end - start) * u, y: 0.5, isDragging: false)
        }
        let cursor = smooth ? CursorMotion.smoothedPath(samples: raw, clicks: clicks, sigma: 0.085) : raw
        let follow = CursorFollow.offsets(duration: 6, segments: cues, settings: settings, cursor: cursor,
                                          strength: settings.resolvedZoomFollowsCursor)
        var centers: [Double] = []
        for i in 0...720 {
            let time = Double(i) / 120
            let base = TimelineMath.zoomState(at: time, segments: cues, settings: settings)
            let framed = CursorFollow.framedZoom(base, at: time, samples: follow)
            let center = framed.centerX
            let x = TimelineMath.cursorPosition(at: time, samples: cursor)!.x
            if abs(x - center) * framed.scale > 0.5 {
                failures.append("cursor pan: \(scale)× pointer left the viewport at \(time)s")
                break
            }
            if i.isMultiple(of: 2), (1...2.25).contains(time) { centers.append(center * scale * 1920) }
        }
        return centers
    }
    // At rest the pointer is fixed in the recording. Every pixel the lens
    // still travels is a pixel of backwards cursor drift in the rendered shot.
    for click in [false, true] {
        let centers = sweep(from: 0.5, to: 0.75, duration: 0.65, scale: 1.75, click: click)
        let arrival = 45 // 1.75s relative to the first frame at 1s
        guard centers.count > arrival else { continue } // sweep already reported a visibility failure
        expect(centers.prefix(7).allSatisfy { abs($0 - 1680) < 1e-6 },
               "camera lead must not precede cursor movement")
        expect(centers.last! - centers[arrival] < 210,
               "complete most of the pan during the move, including a click on arrival")
        expect(zip(centers, centers.dropFirst()).allSatisfy { $1 >= $0 - 1e-6 },
               "the lens must not reverse while settling at a control")
    }

    let arrivals = [0.25, 0.75, 2.0].map { speed -> Double in
        var cue = shot
        cue.zoomFollowSpeed = speed
        let result = track(path, cue: cue)
        return CursorFollow.offset(at: 1.15, samples: result).dx
    }
    expect(arrivals[0] < arrivals[1] && arrivals[1] < arrivals[2],
           "per-cue follow speeds stay distinct on a continuous stroke")

    _ = sweep(from: 0.28, to: 0.89, duration: 0.4, scale: 2.5, click: true)
    _ = sweep(from: 0.25, to: 0.98, duration: 0.8, scale: 2.5)
    _ = sweep(from: 0.75, to: 0.02, duration: 0.8, scale: 2.5)
    for magnification in [1.75, 2.5] {
        _ = sweep(from: 0.15, to: 0.95, duration: 0.14, scale: magnification, click: true)
        _ = sweep(from: 0.85, to: 0.05, duration: 0.14, scale: magnification, click: true)
    }
    // The old edge filter anticipated an upcoming flick by 320 px, dragging
    // the resting arrow backwards. At default zoom keep lead below 5%.
    for (from, to) in [(0.15, 0.95), (0.85, 0.05)] {
        let centers = sweep(from: from, to: to, duration: 17.0 / 120, scale: 1.75)
        let resting = from < 0.5 ? 960.0 : 1.75 * 1920 - 960
        expect(centers.prefix(7).allSatisfy { abs($0 - resting) < 0.05 * 1920 },
               "do not move the lens across a stationary control ahead of a fast sweep")
    }
    let flick = sweep(from: 0.15, to: 0.95, duration: 0.14, scale: 3, click: true)
    let flickSpeeds = zip(flick, flick.dropFirst()).map { $1 - $0 }
    expect(flickSpeeds.allSatisfy { abs($0) < 530 },
           "a 140 ms flick should spread edge catch-up across multiple frames")
    expect(zip(flickSpeeds, flickSpeeds.dropFirst()).allSatisfy { abs($1 - $0) < 160 },
           "a short, high-magnification flick must not snap to the safety margin")
    let quick = sweep(from: 0.5, to: 0.91, duration: 0.32, scale: 2, smooth: false)
    let speeds = zip(quick, quick.dropFirst()).map { $1 - $0 }
    expect(speeds.allSatisfy { $0 >= -1e-6 }, "a straight swipe must not rewind the camera")
    expect(zip(speeds, speeds.dropFirst()).allSatisfy { abs($1 - $0) < 12 },
           "edge correction should ease into the pan without a velocity spike at 60 fps")

    // An entire 3× viewport crossed in a fraction of a second. Turn on
    // odd 120 Hz ticks to exercise clicks between camera observations.
    var tight = ProjectSettings()
    tight.zoomScale = 3
    for leg in [8, 16, 24] {
        for span in [0.28, 0.34, 0.47, 0.70] {
            let start = 181, end = start + 4 * leg
            let input = (0...600).map { i -> CursorSample in
                let u = Double((i - start).clamped(to: 0...(end - start))) / Double(leg)
                let delta = span * (0.5 - abs(u.truncatingRemainder(dividingBy: 2) - 1))
                return .init(time: Double(i) / 120, x: 0.5 + delta, y: 0.5 - 0.8 * delta)
            }
            let taps = ([12] + Array(stride(from: start, through: end, by: leg))).map { i in
                ClickEvent(time: input[i].time, x: input[i].x, y: input[i].y, button: .left)
            }
            for manual in [false, true] {
                let cues = manual
                    ? [ZoomSegment(start: 0, end: 5, targetX: input[0].x, targetY: input[0].y, scale: 3, kind: .manual)]
                    : TimelineMath.generateZoomSegments(from: taps, duration: 5, settings: tight)
                let path = CursorMotion.smoothedPath(samples: input, clicks: manual ? [] : taps, sigma: 0.085)
                let follow = CursorFollow.offsets(duration: 5, segments: cues, settings: tight, cursor: path,
                                                  strength: tight.resolvedZoomFollowsCursor)
                func frame(_ t: Double) -> ZoomState {
                    let base = TimelineMath.zoomState(at: t, segments: cues, settings: tight)
                    return CursorFollow.framedZoom(base, at: t, samples: follow)
                }
                var travel = 0.0, worst = 0.0, lensChange = 0.0
                var previous = frame(input[start].time)
                for i in start...end {
                    let time = input[i].time
                    let point = TimelineMath.cursorPosition(at: time, samples: path)!
                    let zoom = frame(time)
                    let mapped = ZoomFrameTransform(state: zoom, width: 1920, height: 1080).mappedPoint(x: point.x, y: point.y)
                    worst = max(worst, abs(mapped.x - 0.5), abs(mapped.y - 0.5))
                    travel += hypot(zoom.centerX - previous.centerX, zoom.centerY - previous.centerY) * zoom.scale
                    lensChange += abs(zoom.scale - previous.scale)
                    previous = zoom
                }
                let label = "3× reversal, leg \(leg), span \(span), manual \(manual)"
                expect(worst <= 0.5, "\(label) lost a hotspot (\(worst))")
                if manual {
                    expect(lensChange == 0 && previous.scale == 3, "\(label) changed fixed magnification")
                } else if span >= 0.47 && leg <= 16 {
                    expect(travel < 0.05 && lensChange < 0.01, "\(label) chased the pointer or pumped the lens")
                    expect(frame(input[end].time + 0.9).scale == 3, "\(label) did not return to 3×")
                }
            }
        }
    }
    // A cut in the middle of a burst must leave two independent shots.
    // A weak/off follow setting deliberately retains the authored composition.
    let cue = ZoomSegment(start: 0, end: 5, targetX: 0.2, targetY: 0.5, scale: 3)
    let flashes = (0...600).map { i -> CursorSample in
        let leg = Double((i - 181).clamped(to: 0...64)) / 16
        let position = 1 - abs(leg.truncatingRemainder(dividingBy: 2) - 1)
        return .init(time: Double(i) / 120, x: 0.2 + 0.6 * position, y: 0.5)
    }
    // Two fast groups separated by enough time to almost close and reopen,
    // but too little time to read the close-up. Hold one shot across the gap.
    let paired = flashes.map { point -> CursorSample in
        let index = Int((point.time * 120).rounded())
        return .init(time: point.time, x: index >= 320 ? flashes[index - 200].x : point.x, y: point.y)
    }
    let common = CursorFollow.offsets(duration: 5, segments: [cue], settings: tight, cursor: paired,
                                      strength: tight.resolvedZoomFollowsCursor)
    expect((200...420).allSatisfy { tick in
        let t = Double(tick) / 120
        let base = TimelineMath.zoomState(at: t, segments: [cue], settings: tight)
        return CursorFollow.framedZoom(base, at: t, samples: common).scale < 1.6
    }, "adjacent rapid moves should not cause a brief zoom pulse")

    let cut = 2.037
    let isolated = CursorFollow.offsets(duration: 5, segments: [cue], settings: tight, cursor: flashes,
                                        strength: tight.resolvedZoomFollowsCursor, discontinuities: [cut])
    for t in [cut.nextDown, cut, cut + 0.01] {
        let base = TimelineMath.zoomState(at: t, segments: [cue], settings: tight)
        expect(CursorFollow.framedZoom(base, at: t, samples: isolated).scale == 3, "burst widening leaked across a cut")
    }
    for strength in [0.0, 0.2] {
        let follow = CursorFollow.offsets(duration: 5, segments: [cue], settings: tight, cursor: flashes, strength: strength)
        let base = TimelineMath.zoomState(at: 1.75, segments: [cue], settings: tight)
        expect(CursorFollow.framedZoom(base, at: 1.75, samples: follow).scale == 3, "weak follow changed magnification")
    }
    var fixed = cue
    fixed.kind = .manual
    var raw = tight
    raw.cursorAnimation = .none
    let fixedTrack = CursorFollow.offsets(duration: 5, segments: [fixed], settings: raw, cursor: flashes,
                                         strength: raw.resolvedZoomFollowsCursor)
    expect(flashes[181...245].allSatisfy { point in
        let base = TimelineMath.zoomState(at: point.time, segments: [fixed], settings: raw)
        let frame = CursorFollow.framedZoom(base, at: point.time, samples: fixedTrack)
        return frame.scale == 3 && abs(point.x - frame.centerX) * frame.scale <= 0.5
    }, "a fixed 3× shot with raw input lost a turn between ticks")

    for x in [0.02, 0.98] {
        let edge = ZoomSegment(start: 0, end: 5, targetX: x, targetY: 1 - x, scale: 3)
        expect((0...120).allSatisfy { tick in
            let zoom = TimelineMath.zoomState(at: Double(tick) / 120, segments: [edge], settings: tight)
            return max(abs(x - zoom.centerX), abs(1 - x - zoom.centerY)) * zoom.scale <= 0.5
        }, "an automatic entrance must keep the corner target visible")
    }
    return failures
}
