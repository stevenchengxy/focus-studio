import Foundation

/// An immutable camera path. Building it once preserves the history of interrupted
/// moves when seeking, rendering out of order, or simulating the cursor at 60 Hz.
struct ZoomCameraPath {
    private struct Section {
        let cue: ZoomSegment
        let timing: ResolvedZoomTiming
        let automatic: AutomaticShot?
        var start: Double { timing.start }
        var end: Double { timing.end }

        init(_ cues: ArraySlice<ZoomSegment>, settings: ProjectSettings) {
            cue = cues.first!
            let hasPans = !cue.isInstant && cue.automaticSource?.focusPoints?.isEmpty == false
            automatic = cues.count > 1 || hasPans ? AutomaticShot(cues, settings: settings) : nil
            timing = automatic?.timing ?? ZoomTiming.resolve(cue, settings: settings)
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
        let cues = segments.filter {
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

    func evaluate(at time: Double) -> (state: ZoomState, followSpeed: Double) {
        guard time.isFinite else { return (ZoomState(), settings.resolvedZoomFollowSpeed) }
        let end = partition(count: sections.count) { sections[$0].start <= time }
        let first = partition(count: end) { prefixEnds[$0] < time }
        // An isolated instant block includes its last frame. At a join the
        // incoming shot owns the boundary, including a cut to unzoomed footage.
        let beginsShot = (end > 0 && sections[end - 1].start == time) || hardCuts.contains(time)
        var scale = 1.0, x = 0.5, y = 0.5, progress = 0.0, focusCoverage = 0.0
        var motion = SIMD3<Double>.zero
        var speed = settings.resolvedZoomFollowSpeed
        var previous: (x: Double, y: Double, end: Double)?
        for index in first..<end {
            let section = sections[index]
            guard time < section.end || (time == section.end && !beginsShot) else { continue }
            let layer = section.contribution(at: time, settings: settings, after: previous)
            scale += (layer.scale - scale) * layer.amount
            progress += (1 - progress) * layer.amount
            x += (layer.x - x) * layer.focus
            y += (layer.y - y) * layer.focus
            motion += (layer.motion - motion) * layer.amount
            if layer.focus > 0 {
                let retained = (1 - layer.focus) * focusCoverage
                focusCoverage = retained + layer.focus
                speed = retained == 0 ? layer.speed : speed + (layer.speed - speed) * (layer.focus / focusCoverage)
            }
            previous = (layer.x, layer.y, section.end)
        }
        return (ZoomState(scale: scale, centerX: TimelineMath.clampedFocus(x, scale: scale),
                          centerY: TimelineMath.clampedFocus(y, scale: scale), progress: progress,
                          rotationRadians: motion.x, offsetX: motion.y, offsetY: motion.z), speed)
    }
}

private struct CameraContribution {
    let scale, x, y, speed, amount, focus: Double
    let motion: SIMD3<Double>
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
            let velocity = previous?.velocity(at: start, style: settings.screenAnimation) ?? .zero
            let distance = hypot(target.y - source.y, target.z - source.z)
            // Only borrow time actually shared by both cues. Explicit transition
            // durations and typing focus arrive exactly at the editor's boundary.
            let spare = max(0, (previous?.cue.end ?? start) - arrival.fullZoomStart)
            let extendedPan = cue.automaticEntrance == .inherited && arrival.easeIn > 0 && cue.automaticSource?.typingActivity?.isEmpty != false
                ? min(spare, TimelineMath.handoffPanExtension, distance * TimelineMath.handoffPanSecondsPerUnit) : 0
            // Integrating a smooth stop travels at most half the braking time
            // times the incoming speed. Bound that distance in visible-frame units.
            let screenSpeed = hypot(velocity.y, velocity.z) * max(source.x, target.x)
            let brake = min(0.17, arrival.easeIn, screenSpeed > 0 ? 0.09 / screenSpeed : 0.17)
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
                                  amount: weight, focus: weight, motion: move.motion(at: time, settings: settings))
    }
}

private struct CameraMove {
    let cue: ZoomSegment
    let start, lensDuration, panDuration: Double
    /// Components are magnification, focal x/y and cursor-follow rate.
    let source, target, incomingVelocity: SIMD4<Double>
    let brakeDuration: Double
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
        let u = brakeDuration > 0 ? min(1, elapsed / brakeDuration) : 1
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
