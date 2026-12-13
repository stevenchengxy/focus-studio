import Foundation

/// An immutable camera path. Building it once preserves the history of interrupted
/// moves when seeking, rendering out of order, or simulating the cursor at 60 Hz.
struct ZoomCameraPath {
    private struct Section {
        let cue: ZoomSegment
        let timing: ResolvedZoomTiming
        let automatic: AutomaticShot?
        let strength: Double
        var start: Double { timing.start }
        var end: Double { timing.end }

        init(_ cues: ArraySlice<ZoomSegment>, settings: ProjectSettings) {
            cue = cues.first!
            let hasPans = !cue.isInstant && cue.automaticSource?.focusPoints?.isEmpty == false
            automatic = cues.count > 1 || hasPans ? AutomaticShot(cues, settings: settings) : nil
            timing = automatic?.timing ?? ZoomTiming.resolve(cue, settings: settings)
            // A click just before a cut can squeeze a whole in/hold/out into
            // a handful of frames. Ease the travel of that shot toward zero
            // without changing its editable scale or its captured clicks.
            // Judge the whole shot, never the time left after its last click.
            if cues.count == 1, cue.automaticEntrance != nil, cue.automaticSource?.eventTime != nil,
               cue.motionPreset == .classic, cue.scale == settings.zoomScale,
               timing.easeIn > 0, timing.easeOut > 0,
               timing.easeIn < settings.zoomEaseIn, timing.easeOut < settings.zoomEaseOut {
                let fullTravelTime = min(1.5, settings.zoomEaseIn + settings.zoomEaseOut)
                strength = TimelineMath.smootherStep(timing.duration / fullTravelTime)
            } else {
                strength = 1
            }
        }

        func contribution(at time: Double, settings: ProjectSettings,
                          after previous: (x: Double, y: Double, end: Double)?) -> CameraContribution {
            if let automatic { return automatic.contribution(at: time, settings: settings) }
            let style = settings.screenAnimation
            let scale = max(1, cue.scale)
            let x = TimelineMath.clampedFocus(cue.targetX, scale: scale)
            let y = TimelineMath.clampedFocus(cue.targetY, scale: scale)
            let incoming = timing.easeIn > 0 ? TimelineMath.transitionAmount((time - start) / timing.easeIn, style: style, isEntering: true) : 1
            let outgoing = timing.easeOut > 0 ? TimelineMath.transitionAmount((end - time) / timing.easeOut, style: style, isEntering: false) : 1
            let amount = min(incoming, outgoing)
            var focus = amount
            if let previous, !cue.isInstant, (cue.automaticEntrance == .inherited || cue.zoomEaseIn == nil), timing.easeIn > 0, cue.automaticSource?.typingActivity?.isEmpty != false {
                let distance = hypot(x - previous.x, y - previous.y)
                let spare = max(0, previous.end - timing.fullZoomStart)
                let extensionTime = min(spare, TimelineMath.handoffPanExtension, distance * TimelineMath.handoffPanSecondsPerUnit)
                let pan = TimelineMath.transitionAmount((time - start) / (timing.easeIn + extensionTime), style: style, isEntering: true)
                focus = min(outgoing, pan)
            }
            let motion = TimelineMath.motionOffset(for: cue, at: time, settings: settings)
            return CameraContribution(scale: scale, x: x, y: y, speed: cue.resolvedZoomFollowSpeed(settings: settings),
                                      amount: amount, focus: focus, motion: SIMD3(motion.rotation, motion.x, motion.y))
        }
    }

    private let settings: ProjectSettings
    private let sections: [Section]
    private let prefixEnds: [Double]
    private let hardCuts: Set<Double>

    init(segments: [ZoomSegment], settings: ProjectSettings, discontinuities: [Double] = []) {
        self.settings = settings
        let sorted = segments.filter {
            $0.isEnabled && $0.start.isFinite && $0.end.isFinite && $0.end > max(0, $0.start)
                && $0.targetX.isFinite && $0.targetY.isFinite && $0.scale.isFinite
        }.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            let lhs = $0.automaticSource?.eventTime ?? $0.start
            let rhs = $1.automaticSource?.eventTime ?? $1.start
            return lhs == rhs ? $0.id.uuidString < $1.id.uuidString : lhs < rhs
        }
        hardCuts = Set(discontinuities.filter(\.isFinite))
        let cuts = hardCuts.sorted()
        let cues = Self.joinSplitZooms(sorted, cuts: hardCuts)
        var paths: [Section] = []
        var first = 0, nextCut = 0
        // Manual and instantaneous cues are independent layers. Only the link
        // immediately across one of them (or a hard cut) is broken. Previously
        // compiled automatic moves keep playing underneath a manual overlay.
        for index in cues.indices {
            let cue = cues[index]
            let start = max(0, cue.start)
            let crossedCut = nextCut < cuts.count && cuts[nextCut] <= start
            while nextCut < cuts.count && cuts[nextCut] <= start { nextCut += 1 }
            let authored = cue.automaticEntrance == nil
            if index > first, authored || crossedCut || start >= cues[index - 1].end {
                paths.append(Section(cues[first..<index], settings: settings))
                first = index
            }
            if authored {
                paths.append(Section(cues[index...index], settings: settings))
                first = index + 1
            }
        }
        if first < cues.count { paths.append(Section(cues[first...], settings: settings)) }
        sections = paths
        var end = -Double.infinity
        prefixEnds = paths.map { end = max(end, $0.end); return end }
    }

    /// Split clips stay independently editable. Compile one camera move only
    /// when both the source and edited timeline still run continuously.
    private static func joinSplitZooms(_ cues: [ZoomSegment], cuts: Set<Double>) -> [ZoomSegment] {
        guard cues.contains(where: { $0.automaticSource?.splitOrigin != nil }) else { return cues }
        var result: [ZoomSegment] = []
        var indices: [UUID: Int] = [:]
        for cue in cues {
            guard let link = cue.automaticSource?.splitOrigin else { result.append(cue); continue }
            if let i = indices[link.id], let first = result[i].automaticSource?.splitOrigin,
               abs(cue.start - result[i].end) < 1e-6,
               abs(link.offset - first.offset - (cue.start - result[i].start)) < 1e-6,
               !cuts.contains(where: { abs($0 - cue.start) < 1e-6 }),
               !cue.isInstant, !result[i].isInstant,
               result[i].scale == cue.scale, result[i].motionPreset == cue.motionPreset,
               result[i].zoomFollowSpeed == cue.zoomFollowSpeed, result[i].automaticEntrance == cue.automaticEntrance,
               result[i].zoomEaseIn == cue.zoomEaseIn, result[i].zoomEaseOut == cue.zoomEaseOut {
                let delta = cue.start - result[i].start
                var points = result[i].automaticSource?.focusPoints ?? []
                let x = points.last?.x ?? result[i].targetX
                let y = points.last?.y ?? result[i].targetY
                // A pivot exactly on the split became the right piece's anchor.
                if link.startsAtPivot || (x == cue.targetX && y == cue.targetY) {
                    if link.startsAtPivot { points.append(.init(offset: delta, x: cue.targetX, y: cue.targetY)) }
                    for point in cue.automaticSource?.focusPoints ?? [] {
                        points.append(.init(offset: delta + point.offset, x: point.x, y: point.y))
                    }
                    result[i].automaticSource?.focusPoints = points.isEmpty ? nil : points
                    if result[i].automaticSource?.eventTime == nil {
                        result[i].automaticSource?.eventTime = cue.automaticSource?.eventTime
                    }
                    if result[i].automaticSource?.typingActivity?.isEmpty != false {
                        result[i].automaticSource?.typingActivity = cue.automaticSource?.typingActivity
                    }
                    result[i].end = cue.end
                    continue
                }
            }
            indices[link.id] = result.count
            result.append(cue)
        }
        return result
    }

    func evaluate(at time: Double) -> (state: ZoomState, followSpeed: Double, panTarget: SIMD2<Double>?) {
        guard time.isFinite else { return (ZoomState(), settings.resolvedZoomFollowSpeed, nil) }
        let end = partition(count: sections.count) { sections[$0].start <= time }
        let first = partition(count: end) { prefixEnds[$0] < time }
        // An isolated instant block includes its last frame. At a join the
        // incoming shot owns the boundary, including a cut to unzoomed footage.
        let beginsShot = (end > 0 && sections[end - 1].start == time) || hardCuts.contains(time)
        var scale = 1.0, x = 0.5, y = 0.5, progress = 0.0, focusCoverage = 0.0
        var motion = SIMD3<Double>.zero
        var speed = settings.resolvedZoomFollowSpeed
        var panTarget: SIMD2<Double>?
        var previous: (x: Double, y: Double, end: Double)?
        for index in first..<end {
            let section = sections[index]
            guard time < section.end || (time == section.end && !beginsShot) else { continue }
            let layer = section.contribution(at: time, settings: settings, after: previous)
            let amount = layer.amount * section.strength
            let focus = layer.focus * section.strength
            scale += (layer.scale - scale) * amount
            progress += (1 - progress) * amount
            // At 3×, halfway through the zoom the lens is already 2×.
            // A linear centre tween would crop a target near a source edge.
            // Match the available pan room on edge-bound automatic shots.
            func axisFocus(_ target: Double) -> Double {
                guard previous == nil, section.cue.automaticEntrance != nil,
                      section.cue.motionPreset == .classic, layer.scale >= 2, focus == amount else { return focus }
                let room = 0.5 - 0.5 / layer.scale
                let edge = TimelineMath.smootherStep((abs(target - 0.5) / room - 0.75) / 0.25)
                return focus + (focus * layer.scale / scale - focus) * edge
            }
            x += (layer.x - x) * axisFocus(layer.x)
            y += (layer.y - y) * axisFocus(layer.y)
            motion += (layer.motion - motion) * amount
            if focus > 0 {
                panTarget = layer.panTarget
                let retained = (1 - focus) * focusCoverage
                focusCoverage = retained + focus
                speed = retained == 0 ? layer.speed : speed + (layer.speed - speed) * (focus / focusCoverage)
            }
            previous = (layer.x, layer.y, section.end)
        }
        return (ZoomState(scale: scale, centerX: TimelineMath.clampedFocus(x, scale: scale),
                          centerY: TimelineMath.clampedFocus(y, scale: scale), progress: progress,
                          rotationRadians: motion.x, offsetX: motion.y, offsetY: motion.z), speed, panTarget)
    }
}

private struct CameraContribution {
    let scale, x, y, speed, amount, focus: Double
    let motion: SIMD3<Double>
    var panTarget: SIMD2<Double>?
}

/// Only the latest automatic focus owns the shot. Its exit returns directly
/// to overview, even if an older, superseded cue had a longer saved tail.
private struct AutomaticShot {
    let timing: ResolvedZoomTiming
    let moves: [CameraMove]

    init(_ cues: ArraySlice<ZoomSegment>, settings: ProjectSettings) {
        let first = cues.first!, last = cues.last!
        var envelope = first
        envelope.end = last.end
        envelope.zoomEaseIn = ZoomTiming.resolve(first, settings: settings).easeIn
        envelope.zoomEaseOut = ZoomTiming.resolve(last, settings: settings).easeOut
        timing = ZoomTiming.resolve(envelope, settings: settings)

        var compiled: [CameraMove] = []
        func appendMove(_ cue: ZoomSegment, to point: ZoomFocusPoint? = nil) {
            let scale = max(1, cue.scale)
            let target = SIMD4(scale, TimelineMath.clampedFocus(point?.x ?? cue.targetX, scale: scale),
                               TimelineMath.clampedFocus(point?.y ?? cue.targetY, scale: scale), cue.resolvedZoomFollowSpeed(settings: settings))
            var arrival = ZoomTiming.resolve(cue, settings: settings)
            if let point {
                arrival.start += point.offset
                arrival.easeIn = min(arrival.easeIn, arrival.end - arrival.start)
            }
            let previous = compiled.last
            let start = arrival.start
            let source = previous?.pose(at: start, style: settings.screenAnimation) ?? target
            var velocity = previous?.velocity(at: start, style: settings.screenAnimation) ?? .zero
            let distance = hypot(target.y - source.y, target.z - source.z)
            // Only borrow time actually shared by both cues. Explicit transition
            // durations and typing focus arrive exactly at the editor's boundary.
            let spare = max(0, (previous?.cue.end ?? start) - arrival.fullZoomStart)
            let extendedPan = cue.automaticEntrance == .inherited && arrival.easeIn > 0 && cue.automaticSource?.typingActivity?.isEmpty != false
                ? min(spare, TimelineMath.handoffPanExtension, distance * TimelineMath.handoffPanSecondsPerUnit) : 0
            // Integrating a smooth stop travels at most half the braking time
            // times the incoming speed. Bound that distance in visible-frame units.
            let screenSpeed = hypot(velocity.y, velocity.z) * max(source.x, target.x)
            var brake = SIMD4(repeating: min(0.17, arrival.easeIn, screenSpeed > 0 ? 0.09 / screenSpeed : 0.17))
            // A new click can land just ahead of an unfinished pan. Stop the
            // inherited drift by that coordinate (v * duration / 2), or it
            // would overshoot and then pan backwards. Keep the other axis
            // independent and allow a real reversal to brake normally.
            for axis in 1...2 where velocity[axis] != 0 {
                let remaining = target[axis] - source[axis]
                if remaining == 0 {
                    velocity[axis] = 0
                } else if remaining.sign == velocity[axis].sign {
                    brake[axis] = min(brake[axis], 2 * remaining / velocity[axis])
                }
            }
            let motion = previous?.motion(at: start, settings: settings) ?? .zero
            compiled.append(CameraMove(cue: cue, start: start, lensDuration: arrival.easeIn,
                                       panDuration: arrival.easeIn + extendedPan, source: source,
                                       target: target, incomingVelocity: velocity, brakeDuration: brake,
                                       priorMotion: motion, startsShot: previous == nil))
        }
        // Compile internal destinations against the same lens and motion clock.
        // Even a long chain can then be scrubbed by binary search.
        for index in cues.indices {
            let cue = cues[index]
            appendMove(cue)
            guard let points = cue.automaticSource?.focusPoints else { continue }
            let limit = index + 1 < cues.endIndex ? min(cue.end, cues[index + 1].start) : cue.end
            for point in points where point.x.isFinite && point.y.isFinite &&
                point.offset >= 0 && cue.start + point.offset < limit &&
                cue.start + point.offset >= compiled.last!.start {
                appendMove(cue, to: point)
            }
        }
        moves = compiled
    }

    func contribution(at time: Double, settings: ProjectSettings) -> CameraContribution {
        let index = max(0, partition(count: moves.count) { moves[$0].start <= time } - 1)
        let move = moves[index]
        let style = settings.screenAnimation
        let incoming = timing.easeIn > 0 ? TimelineMath.transitionAmount((time - timing.start) / timing.easeIn, style: style, isEntering: true) : 1
        let outgoing = timing.easeOut > 0 ? TimelineMath.transitionAmount((timing.end - time) / timing.easeOut, style: style, isEntering: false) : 1
        let weight = min(incoming, outgoing)
        let pose = move.pose(at: time, style: style)
        return CameraContribution(scale: max(1, pose.x), x: pose.y, y: pose.z,
                                  speed: pose.w.clamped(to: ProjectSettings.zoomFollowSpeedRange),
                                  amount: weight, focus: weight, motion: move.motion(at: time, settings: settings),
                                  panTarget: SIMD2(move.target.y, move.target.z))
    }
}

private struct CameraMove {
    let cue: ZoomSegment
    let start, lensDuration, panDuration: Double
    /// Components are magnification, focal x/y and cursor-follow rate.
    let source, target, incomingVelocity: SIMD4<Double>
    let brakeDuration: SIMD4<Double>
    let priorMotion: SIMD3<Double>
    let startsShot: Bool

    func pose(at time: Double, style: ScreenAnimationStyle) -> SIMD4<Double> {
        let elapsed = max(0, time - start)
        guard elapsed < panDuration else { return target }
        let pan = elapsed / panDuration
        let lens = lensDuration > 0 ? min(1, elapsed / lensDuration) : 1
        let focus = TimelineMath.transitionAmount(pan, style: style, isEntering: true)
        let zoom = TimelineMath.transitionAmount(lens, style: style, isEntering: true)
        // Integrate velocity falling from its measured value to zero on a
        // smoothstep. Acceleration is zero at both ends of this short brake.
        // The destination then takes over the extrapolated position exactly.
        // A zero-duration move already returned its destination above.
        let u = pointwiseMin(elapsed / brakeDuration, SIMD4(repeating: 1))
        let distance = brakeDuration * (u - u * u * u * (1 - 0.5 * u))
        let origin = source + incomingVelocity * distance
        return origin + (target - origin) * SIMD4(zoom, focus, focus, focus)
    }

    func velocity(at time: Double, style: ScreenAnimationStyle) -> SIMD4<Double> {
        if time == start { return incomingVelocity }
        guard time > start, time < start + panDuration else { return .zero }
        let interval = min(0.0001, time - start)
        return (pose(at: time, style: style) - pose(at: time - interval, style: style)) / interval
    }

    func motion(at time: Double, settings: ProjectSettings) -> SIMD3<Double> {
        guard cue.motionPreset != .classic || priorMotion != .zero else { return .zero }
        let own = TimelineMath.motionOffset(for: cue, at: time, settings: settings)
        if startsShot { return SIMD3(own.rotation, own.x, own.y) }
        let weight = lensDuration > 0 ? TimelineMath.transitionAmount((time - start) / lensDuration, style: settings.screenAnimation, isEntering: true) : 1
        return priorMotion + (SIMD3(own.rotation, own.x, own.y) - priorMotion) * weight
    }
}

/// Index of the first entry for which the ordered predicate is false.
private func partition(count: Int, while predicate: (Int) -> Bool) -> Int {
    var low = 0, high = count
    while low < high {
        let middle = low + (high - low) / 2
        if predicate(middle) { low = middle + 1 } else { high = middle }
    }
    return low
}
