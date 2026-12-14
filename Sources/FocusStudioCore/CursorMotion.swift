import Foundation

/// Pointer motion finishing shared by preview and export.
///
/// Raw mouse samples carry hand jitter and arrive at an uneven rate. The
/// rendered pointer follows a dense, zero-phase smoothed path that is pinned
/// to every click position at the click time, so the arrow still lands exactly
/// where the click ring appears. Cursor shape changes (arrow ↔ I-beam) are
/// confirmed briefly before switching, without overlapping pointer artwork.
public enum CursorMotion {
    /// Dense path sample rate in Hz.
    public static let pathSampleRate = 120.0
    /// Legacy transition argument; stable shapes confirm within 80 ms.
    public static let kindFadeDuration = 0.14

    /// Gaussian smoothing width in seconds for a smoothing style.
    public static func smoothingSigma(for style: CursorAnimationStyle) -> Double {
        switch style {
        case .smooth: return 0.085
        case .medium: return 0.045
        case .rapid: return 0.022
        case .none: return 0
        }
    }

    /// Finish observed movement without rewriting the recording. A long input
    /// gap is a hold, not evidence of a slow sweep. Within each continuous span,
    /// actions and genuine pauses divide free travel from protected dragging.
    public static func smoothedPath(
        samples: [CursorSample],
        clicks: [ClickEvent],
        sigma: Double
    ) -> [CursorSample] {
        let ordered = samples.filter { $0.time.isFinite && $0.x.isFinite && $0.y.isFinite }
            .enumerated().sorted { $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time }
            .map(\.element)
        guard ordered.count > 1, sigma > 0, sigma.isFinite else { return ordered }
        var byTime: [Double: CursorSample] = [:]
        for sample in ordered { byTime[sample.time] = sample }
        let start = ordered[0].time, end = ordered[ordered.count - 1].time
        let validClicks = clicks.filter {
            $0.time.isFinite && $0.x.isFinite && $0.y.isFinite && $0.time >= start && $0.time <= end
        }
        let original = byTime.values.sorted { $0.time < $1.time }
        for click in validClicks {
            var anchor = TimelineMath.cursorPosition(at: click.time, samples: original) ?? ordered[0]
            anchor.time = click.time
            anchor.x = click.x.clamped(to: 0...1)
            anchor.y = click.y.clamped(to: 0...1)
            byTime[click.time] = anchor
        }
        let sorted = byTime.values.sorted { $0.time < $1.time }
        let clickTimes = Set(validClicks.map(\.time))
        var result: [CursorSample] = []
        var lower = 0
        for upper in 1...sorted.count {
            guard upper == sorted.count || sorted[upper].time - sorted[upper - 1].time > 0.25 else { continue }
            let span = Array(sorted[lower..<upper])
            if var hold = result.last, let next = span.first, next.time - hold.time > 0.000_002 {
                // The renderer interpolates the finished path again. An explicit
                // hold at the far end of a gap prevents it inventing motion there.
                hold.time = next.time - 0.000_001
                result.append(hold)
            }
            result += finishContinuousSpan(span, clickTimes: clickTimes, sigma: min(sigma, 0.25))
            lower = upper
        }
        return result
    }

    private struct Dwell {
        var start: Double
        var end: Double
        var x: Double
        var y: Double
        var tremor: Bool
    }

    /// Count excess travel relative to the intended motion. A steady nudge
    /// has no residual, and a single out-and-back covers only twice its peak.
    /// For longer sweeps, measure against progress along the line so varying
    /// speed does not look like lateral shake. Reject substantial backtracking.
    private static func repeatedCorrections(_ points: ArraySlice<CursorSample>, tolerance: Double) -> Bool {
        guard points.count >= 9, let a = points.first, let b = points.last,
              b.time - a.time >= 0.32 else { return false }
        let duration = b.time - a.time
        let vx = b.x - a.x, vy = b.y - a.y
        let lengthSquared = vx * vx + vy * vy
        var peak = 0.0, travel = 0.0, lastX = 0.0, lastY = 0.0
        var u = 0.0
        for p in points {
            if lengthSquared >= 0.04 * 0.04 {
                u = (((p.x - a.x) * vx + (p.y - a.y) * vy) / lengthSquared).clamped(to: u...1)
            } else {
                u = (p.time - a.time) / duration
            }
            let dx = p.x - a.x - vx * u
            let dy = p.y - a.y - vy * u
            peak = max(peak, hypot(dx, dy))
            if peak > tolerance { return false }
            travel += hypot(dx - lastX, dy - lastY)
            lastX = dx
            lastY = dy
        }
        return peak > 0.0005 && travel >= max(5.5, 5 * duration) * peak
    }

    /// Capture is event-driven. A stationary pointer may be represented by
    /// just the last move and the next mouse-down. Dense sources can instead
    /// have hundreds of identical positions followed by a tiny first step.
    /// Split both before fitting noisy clusters, so a step cannot erase a stop.
    private static func pauseBoundaries(_ samples: [CursorSample]) -> [CursorSample] {
        let minimum = 0.08 - 1e-9
        var boundaries: [CursorSample] = []
        var start = 0
        for i in samples.indices {
            let a = samples[i]
            let origin = samples[start]
            if i + 1 < samples.count, a.isDragging == false,
               hypot(samples[i + 1].x - origin.x, samples[i + 1].y - origin.y) < 1e-9 { continue }
            if a.time - origin.time >= minimum { boundaries += [origin, a] }
            start = i + 1
            guard start < samples.count, a.isDragging == false else { continue }
            let b = samples[start]
            guard b.time - a.time >= minimum else { continue }

            // Event silence ends with the first new move, not a sample of
            // the stationary position. Keep that step in the final frame.
            // Require normal cadence nearby to protect low-rate adjustments.
            let before = i > 0 && a.time - samples[i - 1].time <= 0.05
            let after = i + 2 < samples.count && samples[i + 2].time - b.time <= 0.05
            guard before || after else { continue }
            let dx = b.x - a.x, dy = b.y - a.y
            let distance = hypot(dx, dy)
            if distance > 0.003 {
                // A larger first step needs support from the next move.
                guard after, b.isDragging == false else { continue }
                let next = samples[i + 2]
                let nx = next.x - b.x, ny = next.y - b.y
                let stride = hypot(nx, ny)
                guard distance <= stride * 1.25, dx * nx + dy * ny >= distance * stride * 0.8 else { continue }
                // A fast departure after hovering on a menu can span many pixels
                // in one sample. Require a second aligned, closely spaced step
                // before treating the gap as a hold rather than missing data.
                if distance > 0.015 + 1e-9 {
                    guard i + 3 < samples.count, distance <= 0.08 else { continue }
                    let last = samples[i + 3]
                    let lx = last.x - next.x, ly = last.y - next.y
                    let length = hypot(lx, ly)
                    guard next.isDragging == false, last.isDragging == false,
                          last.time - next.time <= 0.05, length >= distance * 0.5,
                          lx * nx + ly * ny >= length * stride * 0.8 else { continue }
                }
            }
            var hold = a
            hold.time = b.time - 1 / 60
            // Leave b in the new glide. Forcing a stop on its first moving
            // sample would make it lurch for one frame before accelerating.
            boundaries += [a, hold]
        }
        return boundaries
    }

    /// A fixed spatial cluster with no sustained direction. Unlike overlapping
    /// sliding windows, this cannot grow into an indefinitely drifting "pause".
    /// A trend check also protects deliberate slow movement within a small area.
    private static func stationaryDwells(_ samples: [CursorSample], tremor: Bool = false) -> [Dwell] {
        guard samples.count > 2 else { return [] }
        let radius = tremor ? 0.013 : 0.003
        let maxIntervals = tremor ? 512 : 256
        func moving(_ a: CursorSample, _ b: CursorSample) -> Bool {
            let edge = tremor ? min(0.005, 0.25 * (b.time - a.time)) : 0.0015
            return hypot(b.x - a.x, b.y - a.y) > edge
        }
        var result: [Dwell] = []
        var lower = 0
        while lower + 1 < samples.count {
            let first = samples[lower]
            guard first.isDragging == false else { lower += 1; continue }
            var upper = lower
            var xmin = first.x, xmax = first.x, ymin = first.y, ymax = first.y
            // Bound the search even for unusually dense imported metadata.
            while upper + 1 < samples.count && upper - lower < maxIntervals {
                let next = samples[upper + 1]
                guard next.isDragging == false,
                      next.time - first.time <= 2,
                      hypot(max(xmax, next.x) - min(xmin, next.x), max(ymax, next.y) - min(ymin, next.y)) <= radius * 2 else { break }
                upper += 1
                xmin = min(xmin, next.x); xmax = max(xmax, next.x)
                ymin = min(ymin, next.y); ymax = max(ymax, next.y)
            }
            // The first step arriving at/leaving a stop may still fit the small
            // spatial box. Do not let that edge turn a true pause into apparent
            // monotonic movement (or freeze the first step of the next gesture).
            var settledLower = lower, settledUpper = upper
            while settledUpper > settledLower + 1, moving(samples[settledLower], samples[settledLower + 1]) {
                settledLower += 1
            }
            while settledUpper > settledLower + 1, moving(samples[settledUpper - 1], samples[settledUpper]) {
                settledUpper -= 1
            }
            let settledFirst = samples[settledLower]
            let duration = samples[settledUpper].time - settledFirst.time
            guard duration >= 0.12 else { lower += 1; continue }
            let values = samples[settledLower...settledUpper]
            if tremor && !repeatedCorrections(values, tolerance: radius * 2) { lower += 1; continue }
            var travel = 0.0, xTravel = 0.0, yTravel = 0.0
            for (a, b) in zip(values, values.dropFirst()) {
                xTravel += abs(b.x - a.x)
                yTravel += abs(b.y - a.y)
                travel += hypot(b.x - a.x, b.y - a.y)
            }
            let netX = abs(samples[settledUpper].x - settledFirst.x)
            let netY = abs(samples[settledUpper].y - settledFirst.y)
            // Vertical tremor must not erase a coherent horizontal adjustment
            // (or vice versa), even when total travel dwarfs the net distance.
            if tremor && (netX > max(0.0005, xTravel * 0.65) || netY > max(0.0005, yTravel * 0.65)) {
                lower += 1
                continue
            }
            let count = Double(values.count)
            let meanTime = values.reduce(0) { $0 + $1.time - settledFirst.time } / count
            let meanX = values.reduce(0) { $0 + $1.x } / count
            let meanY = values.reduce(0) { $0 + $1.y } / count
            var variance = 0.0, covarianceX = 0.0, covarianceY = 0.0
            for point in values {
                let time = point.time - settledFirst.time - meanTime
                variance += time * time
                covarianceX += time * (point.x - meanX)
                covarianceY += time * (point.y - meanY)
            }
            let driftSpeed = hypot(covarianceX, covarianceY) / max(1e-12, variance)
            let trend = driftSpeed * duration
            let net = hypot(netX, netY)
            // A monotonic 2 px adjustment is movement, whereas a stationary
            // cluster containing 2 px hand tremor should settle at one position.
            guard trend <= (tremor ? 0.006 : 0.0012), driftSpeed <= (tremor ? 0.01 : 0.0015),
                  travel < 0.0001 || net / max(travel, 1e-12) < 0.45 else {
                lower += 1
                continue
            }
            let dwell = Dwell(start: settledFirst.time, end: samples[settledUpper].time,
                              x: meanX, y: meanY, tremor: tremor)
            // Merge only around the FIRST cluster centre, never an evolving one.
            if var prior = result.last, dwell.start - prior.end <= 1 / pathSampleRate + 1e-9,
               values.allSatisfy({ hypot($0.x - prior.x, $0.y - prior.y) <= radius }) {
                prior.end = dwell.end
                result[result.count - 1] = prior
            } else { result.append(dwell) }
            lower = settledUpper + 1
        }
        return result
    }

    /// Preserve a long, slow adjustment as one gesture, rather than fitting
    /// consecutive stationary clusters that jump between slightly different means.
    private static func dwellCandidates(in points: [CursorSample], stabilize: Bool) -> [Dwell] {
        guard stabilize, let a = points.first, let b = points.last,
              a.isDragging == false, b.time - a.time >= 0.32 else { return stationaryDwells(points) }
        if hypot(b.x - a.x, b.y - a.y) < 0.04 && repeatedCorrections(points[...], tolerance: 0.014) {
            // Exact rests, clicks and button changes have already split the
            // gesture. Do not turn individual tremor peaks into new anchors.
            return []
        }
        let fine = stationaryDwells(points)
        // Avoid a second cluster scan of dense repeated samples or a steady
        // adjustment. Either must reverse at least one axis to be tremor.
        let sx = b.x >= a.x ? 1.0 : -1.0, sy = b.y >= a.y ? 1.0 : -1.0
        guard zip(points, points.dropFirst()).contains(where: { p, q in
            (q.x - p.x) * sx < 0 || (q.y - p.y) * sy < 0
        }) else { return fine }
        let holds = stationaryDwells(points, tremor: true)
        guard !holds.isEmpty else { return fine }
        var next = 0
        let separate = fine.filter { candidate in
            while next < holds.count && holds[next].end < candidate.start { next += 1 }
            return next == holds.count || candidate.end < holds[next].start
        }
        return (separate + holds).sorted { $0.start < $1.start }
    }

    /// Join two half smoother-step curves with a constant-speed middle.
    /// Scale the ramps with the chosen style. A fixed 100 ms floor made
    /// medium and rapid indistinguishable, especially on short sweeps.
    private static func glidePhase(_ progress: Double, duration: Double, sigma: Double) -> Double {
        let ramp = min(0.5, max(1 / pathSampleRate, 1.25 * sigma) / duration)
        guard ramp < 0.5 else { return TimelineMath.smootherStep(progress) }
        // The derivative of smootherStep at its midpoint is 15/8.
        let rampDistance = ramp * 8 / 15
        let totalDistance = 2 * rampDistance + (1 - 2 * ramp)
        let edge = min(progress, 1 - progress)
        let distance = edge < ramp
            ? 2 * rampDistance * TimelineMath.smootherStep(edge / (2 * ramp))
            : rampDistance + (edge - ramp)
        let phase = distance / totalDistance
        return progress <= 0.5 ? phase : 1 - phase
    }

    /// Keep a straight path but preserve sustained changes of pace along it.
    /// Only a consistent lead or lag in consecutive time windows can bend the
    /// clock. A single bad coordinate or lateral hand wobble cannot steer it.
    private static func glideClock(_ samples: [CursorSample], sigma: Double) -> [CursorSample] {
        guard samples.count >= 8, let a = samples.first, let b = samples.last else { return [] }
        let duration = b.time - a.time
        let dx = b.x - a.x, dy = b.y - a.y
        let squared = dx * dx + dy * dy
        guard duration >= 0.24, squared >= 0.04 * 0.04 else { return [] }
        let steps = max(4, Int((duration / max(0.06, sigma)).rounded()))
        let step = 1 / Double(steps)
        func deviation(_ u: Double) -> Double {
            let p = TimelineMath.cursorPosition(at: a.time + u * duration, samples: samples) ?? a
            return ((p.x - a.x) * dx + (p.y - a.y) * dy) / squared - u
        }
        // Reuse monotone Hermite interpolation for normalized time → distance.
        // Flat neighbours produce zero endpoint velocity, including at clicks.
        var clock = [CursorSample(time: -step, x: 0, y: 0), CursorSample(time: 0, x: 0, y: 0)]
        var previous = 0.0, evidence = 0.0, phase = 0.0
        for i in 1..<steps {
            let u = Double(i) * step
            let delta = [deviation(u - step / 3), deviation(u), deviation(u + step / 3)].sorted()[1]
            if delta * previous > 0 { evidence = max(evidence, min(abs(delta), abs(previous))) }
            previous = delta
            phase = (u + delta).clamped(to: phase...1)
            clock.append(CursorSample(time: u, x: phase, y: 0))
        }
        guard evidence > 0.06 else { return [] }
        clock.append(CursorSample(time: 1, x: 1, y: 0))
        clock.append(CursorSample(time: 1 + step, x: 1, y: 0))
        let weight = TimelineMath.smootherStep((evidence - 0.06) / 0.10)
        for i in 2...steps {
            let uniform = glidePhase(clock[i].time, duration: duration, sigma: sigma)
            clock[i].x = uniform + (clock[i].x - uniform) * weight
        }
        return clock
    }

    /// A free move may visit a control and immediately double back without
    /// clicking or dwelling there. Keep one apex per sustained reversal.
    private static func turnarounds(_ samples: [CursorSample]) -> [CursorSample] {
        guard samples.count >= 5 else { return [] }
        let window = 0.20
        var left = 0, right = 0
        var nearLeft = 0, nearRight = 0
        var turns: [CursorSample] = []
        var bestScore = 0.0
        for index in 2..<(samples.count - 2) {
            let p = samples[index]
            while left < index, samples[left + 1].time <= p.time - window + 1e-9 { left += 1 }
            while right + 1 < samples.count, samples[right].time < p.time + window - 1e-9 { right += 1 }
            // A 200 ms window can span two back-to-back reversals and see
            // identical endpoints. Check a shorter window too, requiring
            // stronger evidence to distinguish a fast visit from hand jitter.
            while nearLeft < index, samples[nearLeft + 1].time <= p.time - window / 2 + 1e-9 { nearLeft += 1 }
            while nearRight + 1 < samples.count, samples[nearRight].time < p.time + window / 2 - 1e-9 { nearRight += 1 }
            func turnScore(_ lower: Int, _ upper: Int, fast: Bool) -> Double? {
                let a = samples[lower], b = samples[upper]
                guard min(p.time - a.time, b.time - p.time) >= (fast ? 0.06 : 0.12),
                      !fast || (index - lower >= 3 && upper - index >= 3) else { return nil }
                let ax = p.x - a.x, ay = p.y - a.y, bx = p.x - b.x, by = p.y - b.y
                let incoming = hypot(ax, ay), outgoing = hypot(bx, by)
                // At least a 120 degree turn with support on both sides.
                // Reject isolated spikes, even in an otherwise straight sweep.
                let before = samples[index - 1], after = samples[index + 1]
                guard min(incoming, outgoing) >= (fast ? 0.08 : 0.04),
                      ax * bx + ay * by >= 0.5 * incoming * outgoing,
                      ax * (p.x - before.x) + ay * (p.y - before.y) >= 0,
                      bx * (p.x - after.x) + by * (p.y - after.y) >= 0,
                      hypot(p.x - before.x, p.y - before.y) < incoming * 0.4,
                      hypot(p.x - after.x, p.y - after.y) < outgoing * 0.4 else { return nil }
                return incoming + outgoing
            }
            guard let score = turnScore(left, right, fast: false)
                ?? turnScore(nearLeft, nearRight, fast: true) else { continue }
            if let last = turns.last, p.time - last.time < window,
               p.time - last.time < 0.06 || hypot(p.x - last.x, p.y - last.y) < 0.08 {
                guard score > bestScore else { continue }
                turns[turns.count - 1] = p
            } else {
                turns.append(p)
            }
            bestScore = score
        }
        return turns
    }

    private static func finishContinuousSpan(
        _ samples: [CursorSample], clickTimes: Set<Double>, sigma: Double
    ) -> [CursorSample] {
        guard let first = samples.first, let last = samples.last, last.time > first.time else { return samples }
        var anchors: [Double: CursorSample] = [first.time: first, last.time: last]
        var fixedPositions = clickTimes
        for point in pauseBoundaries(samples) {
            anchors[point.time] = point
            fixedPositions.insert(point.time)
        }
        for index in samples.indices {
            let sample = samples[index]
            if clickTimes.contains(sample.time)
                || (index > 0 && sample.isDragging != samples[index - 1].isDragging) {
                anchors[sample.time] = sample
                fixedPositions.insert(sample.time)
            }
        }
        let actionBoundaries = anchors.keys.sorted()
        let stabilize = sigma >= smoothingSigma(for: .smooth)
        var dwells: [Dwell] = []
        var sampleIndex = 0
        for (start, end) in zip(actionBoundaries, actionBoundaries.dropFirst()) {
            while sampleIndex + 1 < samples.count, samples[sampleIndex + 1].time <= start { sampleIndex += 1 }
            var upper = sampleIndex
            while upper + 1 < samples.count, samples[upper + 1].time <= end { upper += 1 }
            // A synthetic hold can lie between observations. Exclude the
            // pre-gap point from the new gesture's stationary cluster.
            let points = Array(samples[sampleIndex...upper].drop(while: { $0.time < start }))
            let candidates = dwellCandidates(in: points, stabilize: stabilize)
            for (index, candidate) in candidates.enumerated() {
                var dwell = candidate
                // The final mouse-down can be a separate event just beyond the
                // cluster. Pin to that action only when the intervening samples
                // stay on the same target. Never bridge a departure or a drag.
                if dwell.tremor {
                    if index == 0, dwell.start - start <= 0.05, fixedPositions.contains(start),
                       let p = anchors[start], hypot(p.x - dwell.x, p.y - dwell.y) <= 0.003,
                       points.prefix(while: { $0.time < dwell.start }).allSatisfy({ hypot($0.x - p.x, $0.y - p.y) <= 0.013 }) {
                        dwell.start = start
                        dwell.x = p.x
                        dwell.y = p.y
                    }
                    if index == candidates.count - 1, end - dwell.end <= 0.05, fixedPositions.contains(end),
                       let p = anchors[end], hypot(p.x - dwell.x, p.y - dwell.y) <= 0.003,
                       points.reversed().prefix(while: { $0.time > dwell.end }).allSatisfy({ hypot($0.x - p.x, $0.y - p.y) <= 0.013 }) {
                        dwell.end = end
                        dwell.x = p.x
                        dwell.y = p.y
                    }
                }
                dwells.append(dwell)
                for time in [dwell.start, dwell.end] {
                    var point = TimelineMath.cursorPosition(at: time, samples: samples) ?? first
                    point.time = time
                    if !fixedPositions.contains(time) {
                        point.x = dwell.x
                        point.y = dwell.y
                    }
                    anchors[time] = point
                }
            }
        }
        let knots = anchors.values.sorted { $0.time < $1.time }
        // Crossing a link or text field is not a stop. Confirmed shape
        // changes still protect the observed route through those controls.
        let changes = kindChangeIndices(samples)
        var nextChange = 0
        var kind = first.cursorKind
        var output: [CursorSample] = []
        var dwellIndex = 0
        sampleIndex = 0
        for (a, b) in zip(knots, knots.dropFirst()) {
            guard b.time > a.time else { continue }
            while sampleIndex + 1 < samples.count, samples[sampleIndex + 1].time <= a.time { sampleIndex += 1 }
            var upper = sampleIndex
            while upper + 1 < samples.count, samples[upper + 1].time < b.time { upper += 1 }
            let raw = [a] + samples[sampleIndex...upper].filter { $0.time > a.time && $0.time < b.time } + [b]
            let midpoint = (a.time + b.time) / 2
            while dwellIndex < dwells.count, dwells[dwellIndex].end < midpoint { dwellIndex += 1 }
            let dwelling = dwellIndex < dwells.count && dwells[dwellIndex].start <= midpoint && midpoint <= dwells[dwellIndex].end
            let observed = TimelineMath.cursorPosition(at: midpoint, samples: raw) ?? a
            let dragging = observed.isDragging == true
            let distance = hypot(b.x - a.x, b.y - a.y)
            let duration = b.time - a.time
            while nextChange < changes.count, samples[changes[nextChange]].time <= a.time {
                kind = samples[changes[nextChange]].cursorKind
                nextChange += 1
            }
            let freeArrow = kind == .arrow && (nextChange == changes.count || samples[changes[nextChange]].time >= b.time)
            // Preserve the normal easing for free-arrow travel. Only suppress
            // turns when the whole span supports repeated small corrections.
            let freeMove = !dwelling && observed.isDragging == false
                && freeArrow && duration >= 0.12 && duration <= 2.5
            let steady = stabilize && !dwelling && observed.isDragging == false
                && repeatedCorrections(raw[...], tolerance: freeArrow ? 0.028 : 0.014)
            let turns = freeMove && !steady ? turnarounds(raw) : []
            let glide = (steady && distance < 0.04) || (freeMove && (distance >= 0.012 || !turns.isEmpty))
            let clock = glide && turns.isEmpty ? glideClock(raw, sigma: sigma) : []
            if dragging {
                for point in raw where output.last?.time != point.time { output.append(point) }
                continue
            }
            let count = max(1, Int((duration * pathSampleRate - 1e-9).rounded(.up)))
            let times = (0...count).map { $0 == count ? b.time : min(b.time, a.time + Double($0) / pathSampleRate) }
            var start = a, end = turns.first ?? b
            var nextTurn = 0
            var path = times.map { time -> CursorSample in
                var point = TimelineMath.cursorPosition(at: time, samples: raw) ?? a
                point.time = time
                if dwelling || glide {
                    if time > end.time {
                        start = end
                        nextTurn += 1
                        end = nextTurn < turns.count ? turns[nextTurn] : b
                    }
                    let leg = end.time - start.time
                    let progress = ((time - start.time) / leg).clamped(to: 0...1)
                    // Slow, deliberate movements keep their linear pacing.
                    let phase: Double
                    if dwelling { phase = TimelineMath.smootherStep(progress) }
                    else if turns.isEmpty && distance / duration < 0.05 { phase = progress }
                    else if let paced = TimelineMath.cursorPosition(at: progress, samples: clock) { phase = paced.x }
                    else { phase = glidePhase(progress, duration: leg, sigma: sigma) }
                    point.x = start.x + (end.x - start.x) * phase
                    point.y = start.y + (end.y - start.y) * phase
                }
                return point
            }
            if !dwelling && !glide {
                // Shape is not an instruction to replay hand jitter. Hands and
                // I-beams receive a lighter filter, with the original shape times.
                let width = freeArrow ? sigma : min(sigma, 0.045)
                let radius = max(1, Int((3 * width * pathSampleRate).rounded()))
                let kernel = (-radius...radius).map { exp(-0.5 * pow(Double($0) / pathSampleRate / width, 2)) }
                let total = kernel.reduce(0, +)
                let unfiltered = path
                for index in path.indices {
                    var x = 0.0, y = 0.0
                    for (delta, weight) in zip(-radius...radius, kernel) {
                        let source = unfiltered[min(path.count - 1, max(0, index + delta))]
                        x += source.x * weight; y += source.y * weight
                    }
                    path[index].x = x / total; path[index].y = y / total
                }
                let startX = a.x - path[0].x, startY = a.y - path[0].y
                let endX = b.x - path[path.count - 1].x, endY = b.y - path[path.count - 1].y
                let reach = min(duration, max(0.12, 3 * width))
                var progress = 0.0
                for index in path.indices {
                    let left = 1 - TimelineMath.smootherStep((path[index].time - a.time) / reach)
                    let right = 1 - TimelineMath.smootherStep((b.time - path[index].time) / reach)
                    path[index].x = (path[index].x + left * startX + right * endX).clamped(to: 0...1)
                    path[index].y = (path[index].y + left * startY + right * endY).clamped(to: 0...1)
                    // Keep the filtered pace through links, text fields and
                    // long sweeps, removing only lateral noise and rewinds.
                    if steady && distance >= 0.04 {
                        let vx = b.x - a.x, vy = b.y - a.y
                        let dot = (path[index].x - a.x) * vx + (path[index].y - a.y) * vy
                        progress = (dot / (distance * distance)).clamped(to: progress...1)
                        path[index].x = a.x + vx * progress
                        path[index].y = a.y + vy * progress
                    }
                }
            }
            path[0] = a
            path[path.count - 1] = b
            for point in path where output.last?.time != point.time { output.append(point) }
        }
        return output
    }

    /// A confirmed semantic shape, switched without overlapping cursor artwork.
    /// Restarting a cross-fade during a rapid arrow/hand round trip can otherwise
    /// flash the old shape at full opacity and appear to move the pointer tip.
    public static func kindTransition(
        at time: Double,
        samples: [CursorSample],
        changeIndices: [Int],
        fadeDuration: Double = kindFadeDuration
    ) -> (from: CursorKind, to: CursorKind, progress: Double) {
        guard let first = samples.first else { return (.arrow, .arrow, 1) }
        let confirmation = min(0.08, max(0, fadeDuration))
        var low = 0, high = changeIndices.count
        while low < high {
            let middle = (low + high) / 2
            if samples[changeIndices[middle]].time + confirmation <= time { low = middle + 1 } else { high = middle }
        }
        let kind = low > 0 ? samples[changeIndices[low - 1]].cursorKind : first.cursorKind
        return (kind, kind, 1)
    }

    /// Precompute stable changes once during renderer preparation. A brief
    /// hover over a neighbouring control must not produce a flickering hand.
    public static func kindChangeIndices(_ samples: [CursorSample]) -> [Int] {
        guard let first = samples.first else { return [] }
        let raw = samples.indices.dropFirst().filter { samples[$0].cursorKind != samples[$0 - 1].cursorKind }
        var result: [Int] = []
        var stable = first.cursorKind
        for (position, index) in raw.enumerated() {
            let followingTime = position + 1 < raw.count ? samples[raw[position + 1]].time : Double.infinity
            guard followingTime - samples[index].time >= 0.08,
                  samples[index].cursorKind != stable else { continue }
            result.append(index)
            stable = samples[index].cursorKind
        }
        return result
    }

    /// Second-difference energy of a path: a plain jitter measure for tests.
    public static func roughness(_ samples: [CursorSample]) -> Double {
        guard samples.count > 2 else { return 0 }
        var total = 0.0
        for index in 1..<(samples.count - 1) {
            let ddx = samples[index + 1].x - 2 * samples[index].x + samples[index - 1].x
            let ddy = samples[index + 1].y - 2 * samples[index].y + samples[index - 1].y
            total += ddx * ddx + ddy * ddy
        }
        return sqrt(total / Double(samples.count - 2))
    }
}

/// Precomputed viewport framing shared by the player and the exporter. Follow
/// is expressed in fractions of the visible frame, after sampling the pointer
/// at the presentation time and applying the recording's source crop.
public enum CursorFollow {
    public struct Sample: Hashable, Sendable {
        public var time: Double
        public var dx: Double
        public var dy: Double
        var extraHalf = 0.0
        public init(time: Double, dx: Double, dy: Double) {
            self.time = time
            self.dx = dx
            self.dy = dy
        }
    }

    public static let sampleRate = 60.0
    /// Distances from the viewport centre, as a fraction of its visible half-width/height.
    public static let softZone = 0.24
    public static let hardZone = 0.76
    /// Additional room left inside the trigger once a pan has settled.
    private static let framingSlack = 0.12
    /// Spring time constant when settling onto a stationary target.
    public static let response = 0.048

    /// Decide where to frame independently on each axis. A confirmed pan leaves
    /// space between the resting pointer and the next trigger. A reversal within
    /// that space can move the arrow freely while the shot stays put.
    private struct FramingAxis {
        var position = 0.0
        private var target = 0.0
        private var velocity = 0.0
        private var direction = 0.0
        private var lastAdvance = 0.0
        private var pendingDirection = 0.0
        private var pendingSince = 0.0
        private var advancingSince: Double?
        private var previousPointer: Double?
        private var previousAdvance = 0.0
        private var catchingJump = false
        private(set) var reachedEdge = false

        var isFraming: Bool { position != 0 || target != 0 }

        // As an automatic focus catches up to the pointer, retire the same
        // fraction of the earlier pan. Adding both motions overshoots; simply
        // releasing the pan first would pull the picture backwards. Use the
        // reachable destination so a pointer near a source edge works too.
        mutating func rebase(by delta: Double, pointer: Double, bounds: ClosedRange<Double>, travel: Double,
                             following: Bool) {
            guard delta != 0 else { return }
            if let previousPointer { self.previousPointer = previousPointer - delta * travel }
            // An earlier click may still be easing right when the user has
            // already moved back left. Keep the current absolute framing and
            // spring momentum instead of pulling both towards the stale click.
            if following, travel == 1, delta * (pointer + delta) < 0 {
                position = (position - delta).clamped(to: bounds)
                target = (target - delta).clamped(to: bounds)
                return
            }
            let remaining = pointer.clamped(to: bounds) + delta
            let span = max(abs(remaining), abs(position), abs(target), abs(delta))
            let retained = 1 - abs(delta) / span
            position *= retained
            target *= retained
            velocity *= retained
        }

        mutating func hold(at value: Double) {
            self = FramingAxis()
            position = value
            target = value
        }

        mutating func track(_ pointer: Double, half: Double, trigger: Double, limit: Double,
                            bounds: ClosedRange<Double>, time: Double, dt: Double, speed: Double) {
            target = target.clamped(to: bounds)
            // A fast continuous stroke may also cover 10% of the viewport per
            // tick. Only delay isolated jumps, never a sustained outward move.
            let advance = pointer - (previousPointer ?? pointer)
            let continuous = advance * previousAdvance > 0
                && max(abs(advance), abs(previousAdvance)) <= 2.5 * min(abs(advance), abs(previousAdvance))
            previousAdvance = advance
            previousPointer = pointer
            if abs(pointer - position) <= half * limit || continuous {
                catchingJump = false
            } else if !catchingJump, abs(advance) > half * 0.20 {
                catchingJump = true
                direction = 0
                pendingDirection = 0
            }

            // Measure intent against the planned composition, so the same
            // gesture makes one decision even at a slow user-selected pan speed.
            let distance = pointer - target
            let side = distance < 0 ? -1.0 : 1.0
            // A sustained outward stroke can establish intent on the way
            // to the trigger. A reversal, pause or sparse jump must prove
            // itself again rather than borrowing time from that approach.
            if side * advance <= 0 || abs(advance) > half * 0.20 || abs(distance) < half * 0.08 {
                advancingSince = nil
            } else if advancingSince == nil {
                advancingSince = time
            }
            if abs(distance) > half * trigger {
                if pendingDirection != side {
                    pendingDirection = side
                    pendingSince = time
                }
                let confirmation = abs(distance) >= half * limit ? (catchingJump ? 0.06 : 0) : 0.12
                if time - min(advancingSince ?? time, pendingSince) >= confirmation {
                    direction = side
                }
            } else {
                pendingDirection = 0
            }
            if direction != 0 {
                let margin = trigger - CursorFollow.framingSlack
                let proposal = (pointer - direction * half * margin).clamped(to: bounds)
                if direction * (proposal - target) > 0 {
                    target = proposal
                    lastAdvance = time
                } else if time - lastAdvance >= 0.10 {
                    direction = 0
                }
            }

            // Integrate a critically damped spring exactly for this sample.
            // Give travel a gentle lead-in, then converge promptly at rest.
            let settled = TimelineMath.smootherStep((time - lastAdvance) / 0.25)
            let response = 0.11 + (CursorFollow.response - 0.11) * settled
            let omega = (catchingJump ? max(speed, 0.75) : speed) / response
            let decay = exp(-omega * dt)
            let error = position - target
            let slope = velocity + omega * error
            let spring = target + (error + slope * dt) * decay
            let eased = spring.clamped(to: min(position, target)...max(position, target))
            velocity = (velocity - omega * slope * dt) * decay
            if eased != spring { velocity = 0 }

            let edge = eased.clamped(to: (pointer - half * limit)...(pointer + half * limit))
            // Blend into the edge constraint and carry that velocity into the
            // next spring step. A hard projection here kinks a steady sweep.
            let safe = catchingJump ? eased : eased + (edge - eased) * -expm1(-dt * 72)
            reachedEdge = continuous && safe != eased
            if safe != eased { velocity = (safe - position) / dt }
            position = safe.clamped(to: bounds)
            if position != safe { velocity = 0 }
        }
    }

    // The spring prioritizes visibility when a fast sweep reaches the edge.
    // Since the footage is already recorded we can distribute that correction
    // over the approach and the stop. Filter the combined camera centre, so
    // an authored pan and its follow offset do not compete during handoff.
    private struct EdgePan {
        private static let radius = Int(CursorFollow.sampleRate * 0.20)
        private static func kernel(_ radius: Int) -> [Double] {
            (-radius...radius).map { tick in
                (1 + cos(.pi * Double(tick) / Double(radius))) / (2 * Double(radius))
            }
        }
        private static let weights = kernel(radius)
        private static let tightWeights = kernel(radius * 2)

        private struct Frame {
            let center: Double
            let base: Double
            let half: Double
            let pointer: Double
            let speed: Double
            var position: Double
            var range: ClosedRange<Double>
            var curvature = 0.0
        }
        private var frames: [Frame] = []
        private var contacts: [Int] = []

        mutating func append(_ axis: FramingAxis, base: Double, half: Double, pointer: Double, speed: Double, midpoint: Double?) {
            // A fixed lens cannot widen. Reserve the deviation of the real
            // midpoint from the line between camera ticks on both sides of
            // that interval, before relaxing velocity around the constraint.
            var curvature = 0.0
            if let midpoint, let last = frames.last, last.half == half,
               max(abs(midpoint - last.pointer), abs(midpoint - pointer)) < half {
                curvature = abs(midpoint - (last.pointer + pointer) / 2)
                frames[frames.count - 1].curvature = max(last.curvature, curvature)
            }
            if axis.reachedEdge { contacts.append(frames.count) }
            let center = base + axis.position
            frames.append(Frame(center: center, base: base, half: half, pointer: pointer, speed: speed,
                                position: center, range: center...center, curvature: curvature))
        }

        mutating func finish(into result: inout [Sample], axis: WritableKeyPath<Sample, Double>, travel: Double) {
            guard !frames.isEmpty else { return }
            defer {
                frames.removeAll(keepingCapacity: true)
                contacts.removeAll(keepingCapacity: true)
            }
            compensate(into: &result, axis: axis)
            guard frames.count > 1, !contacts.isEmpty else { return }
            let first = result.count - frames.count
            var next = 0
            var repairs: [ClosedRange<Int>] = []
            let radius = Self.radius
            var throughContact = -1
            var room = 0.0
            for index in frames.indices {
                while next + 1 < contacts.count && abs(contacts[next + 1] - index) <= abs(contacts[next] - index) {
                    next += 1
                }
                let distance = abs(contacts[next] - index)
                guard distance < 2 * radius else { continue }
                let frame = frames[index]
                func filtered(_ weights: [Double]) -> Double {
                    var center = 0.0
                    for (tap, weight) in weights.enumerated() {
                        let source = (index + tap - weights.count / 2 + 2).clamped(to: 0...(frames.count - 1))
                        center += frames[source].center * weight
                    }
                    return center
                }
                // Tight shots amplify each pixel of pan. Use a longer window
                // at high zoom while retaining the same visibility constraints.
                let tight = TimelineMath.smootherStep(0.5 / frame.half - 2)
                var center = filtered(Self.weights)
                if tight > 0 {
                    // Measure room once per connected run of edge corrections.
                    // Switching kernels mid-stroke would itself jolt the lens.
                    if next > throughContact {
                        throughContact = next
                        while throughContact + 1 < contacts.count,
                              contacts[throughContact + 1] - contacts[throughContact] < 4 * radius {
                            throughContact += 1
                        }
                        var low = frame.pointer, high = frame.pointer
                        for i in max(0, contacts[next] - radius)...min(frames.count - 1, contacts[throughContact] + radius) {
                            low = min(low, frames[i].pointer)
                            high = max(high, frames[i].pointer)
                        }
                        room = TimelineMath.smootherStep((1.5 - (high - low) / (2 * frame.half)) / 0.8)
                    }
                    if room > 0 { center += (filtered(Self.tightWeights) - center) * (0.5 * tight * room) }
                }
                let boundary = min(index, frames.count - 1 - index)
                let blend = TimelineMath.smootherStep(min(2 - Double(distance) / Double(radius), 2 * Double(boundary) / Double(radius)))
                let desired = frame.center + (center - frame.center) * blend
                // Only confirmed, uninterrupted pans may override an existing
                // composition. Keep deliberate weak follow and cut edges intact.
                let margin = travel == 1 && blend == 1 ? max(0, frame.half * 0.94 - frame.curvature)
                    : max(frame.half * 0.96, abs(frame.pointer - frame.center))
                let bounds = frame.half...(1 - frame.half)
                let lower = (frame.pointer - margin).clamped(to: bounds)
                let upper = (frame.pointer + margin).clamped(to: bounds)
                var range = lower...upper
                if travel == 1, let lead = anticipationLimit(at: index) {
                    let start = (frame.center - lead).clamped(to: range)
                    let end = (frame.center + lead).clamped(to: range)
                    range = start...end
                }
                frames[index].range = range
                frames[index].position = desired.clamped(to: range)

                // A pointwise clamp leaves a sharp kink on the frame where
                // the pointer hits the margin. Repair only its neighbourhood.
                if frames[index].position != desired, frames.count >= 5 {
                    let low = max(2, index - radius), high = min(frames.count - 3, index + radius)
                    if let last = repairs.last, low <= last.upperBound {
                        repairs[repairs.count - 1] = last.lowerBound...high
                    } else { repairs.append(low...high) }
                }
            }
            for range in repairs {
                // Minimize the squared second differences of the camera path
                // subject to keeping the hotspot in view. Alternating passes
                // avoid biasing either direction. One pass pair per radius tick.
                for _ in 0..<radius {
                    for i in range { relax(at: i) }
                    for i in range.reversed() { relax(at: i) }
                }
            }
            for (index, frame) in frames.enumerated() where frame.position != frame.center {
                result[first + index][keyPath: axis] = frame.position - frame.base
            }
        }

        /// Looking ahead smooths an edge correction but can also drag a resting
        /// pointer backwards. Bound both the filter and its subsequent repair.
        /// At default zoom allow up to 4% of the viewport in the last 100 ms.
        /// A 3× shot needs more runway to keep a fast stroke in view.
        private func anticipationLimit(at index: Int) -> Double? {
            let horizon = Self.radius / 2
            let frame = frames[index]
            guard index >= horizon else { return nil }
            for i in (index - horizon)..<index {
                guard frames[i].half == frame.half,
                      abs(frames[i].pointer - frame.pointer) < 0.001,
                      abs(frames[i].center - frame.center) < 0.005 else { return nil }
            }
            var rest = 0
            while rest < horizon, index + rest + 1 < frames.count,
                  abs(frames[index + rest + 1].pointer - frame.pointer) < 0.001 { rest += 1 }
            let ramp = 1 - Double(rest) / Double(horizon)
            let magnification = 0.5 / frame.half
            let tight = TimelineMath.smootherStep((magnification - 1.75) / (3 - 1.75))
            return frame.half * (0.08 * ramp * ramp + 0.44 * tight)
        }

        // A causal spring keeps travelling after the arrow stops. For a confirmed
        // stroke, move some of that travel into the approach. Resample the existing
        // camera, never the pointer or its click times. Cuts already split frames.
        private func compensate(into result: inout [Sample], axis: WritableKeyPath<Sample, Double>) {
            let radius = Self.radius
            let first = result.count - frames.count
            var i = 1, contact = 0
            while i < frames.count {
                let start = i - 1, origin = frames[start]
                let side = frames[i].pointer > origin.pointer ? 1.0 : -1.0
                func continues(_ index: Int) -> Bool {
                    let frame = frames[index]
                    return frame.half == origin.half && frame.speed == origin.speed
                        && (frame.center - frames[index - 1].center) * side >= -1e-12
                }
                while i < frames.count && continues(i) {
                    let step = (frames[i].pointer - frames[i - 1].pointer) * side
                    guard step > 1e-8, step < origin.half * 0.20 else { break }
                    i += 1
                }
                let stop = i - 1
                if stop == start { i += 1 }
                guard stop - start > radius,
                      (frames[stop].center - origin.center) * side > origin.half * 0.01,
                      frames[stop].center != frames[stop].base else { continue }

                // No lead on slow pointing. Taper at both speed extremes so a
                // deliberately slow pan stays slow and a fast one cannot run ahead.
                let stride = (frames[stop].pointer - origin.pointer) * side * Double(radius)
                    / (origin.half * Double(stop - start))
                let speed = ProjectSettings.defaultZoomFollowSpeed
                let upper = ProjectSettings.zoomFollowSpeedRange.upperBound
                let gain = min(origin.speed, speed * (upper - origin.speed) / (upper - speed))
                    * TimelineMath.smootherStep((stride - 0.08) / 0.06)
                guard gain > 0 else { continue }

                var end = stop
                while end + 1 < frames.count && end < stop + 4 * radius && continues(end + 1)
                      && abs(frames[end + 1].pointer - frames[stop].pointer) < origin.half * 0.01 { end += 1 }
                while contact < contacts.count && contacts[contact] < start - 2 * radius { contact += 1 }
                guard end - stop >= radius,
                      contact == contacts.count || contacts[contact] > end + 2 * radius else { continue }
                i = end + 1

                for j in (start + 1)..<end {
                    // Shrink the forward Hann window to zero at the endpoint.
                    // Its longest tap spans 2 radii, so fading over 4 keeps
                    // every sample moving forward even at peak easing slope.
                    let release = TimelineMath.smootherStep(Double(end - j) / Double(4 * radius))
                    var ahead = 0.0
                    for (tap, weight) in Self.weights.enumerated() {
                        let phase = Double(tap) * release
                        let left = min(j + Int(phase), end)
                        let a = frames[left].center, b = frames[min(left + 1, end)].center
                        ahead += (a + (b - a) * (phase - floor(phase))) * weight
                    }
                    let u = min(1, Double(j - start) / Double(2 * radius))
                    let lead = (ahead - frames[j].center) * side * gain * u * (2 - u)
                    let moved = (frames[min(j, stop)].pointer - origin.pointer) * side
                    result[first + j][keyPath: axis] += side * min(lead, moved * 0.5)
                }
            }
        }

        private mutating func relax(at i: Int) {
            let left = frames[i - 1].position, right = frames[i + 1].position
            let outer = frames[i - 2].position + frames[i + 2].position
            let next = (4 * (left + right) - outer) / 6
            // Do not introduce reversals while easing a straight stroke.
            let bounded = next.clamped(to: min(left, right)...max(left, right))
            frames[i].position = bounded.clamped(to: frames[i].range)
        }
    }

    public static func offsets(
        duration: Double,
        segments: [ZoomSegment],
        settings: ProjectSettings,
        cursor: [CursorSample],
        strength: Double,
        sourceCrop: SourceCropInsets = SourceCropInsets(),
        discontinuities: [Double] = [],
        cursorIsAvailable: ((Double) -> Bool)? = nil
    ) -> [Sample] {
        offsets(from: 0, through: duration, segments: segments, settings: settings, cursor: cursor,
                strength: strength, sourceCrop: sourceCrop, discontinuities: discontinuities,
                cursorIsAvailable: cursorIsAvailable)
    }

    /// Simulate a fresh camera for one shot while evaluating authored zooms
    /// and pointer samples on the same presentation clock as the renderer.
    static func offsets(
        from start: Double, through end: Double,
        segments: [ZoomSegment], settings: ProjectSettings, cursor: [CursorSample],
        strength: Double, sourceCrop: SourceCropInsets,
        discontinuities: [Double] = [], cursorIsAvailable: ((Double) -> Bool)? = nil,
        preparedCamera: ZoomCameraPath? = nil
    ) -> [Sample] {
        let strength = strength.isFinite ? strength.clamped(to: 0...1) : 0
        let cues = segments.filter { $0.isEnabled && $0.start.isFinite && $0.end.isFinite }
            .sorted { $0.start < $1.start }
        guard strength > 0, start.isFinite, end.isFinite, end > start, !cursor.isEmpty, !cues.isEmpty else { return [] }

        let camera = preparedCamera ?? ZoomCameraPath(segments: cues, settings: settings, discontinuities: discontinuities)
        // This simulation already starts with zero momentum. A trace may mark
        // its first sample as a cut; skipping that observation would delay the
        // initial follow decision by a frame after an otherwise unchanged trim.
        let cuts = Set(discontinuities.filter { $0.isFinite && $0 > start && $0 <= end }).sorted()
        // A cut is a step, not a pan over the surrounding 60 Hz interval.
        // Represent both sides so preview seeks and off-grid output frames
        // cannot interpolate the previous shot's framing into the next shot.
        let cutEdges = cuts.flatMap { [$0.nextDown, $0] }
        // Exact shot edges plus the original 60 Hz grid, including for cuts
        // between ticks. A fractional cut must not re-time every later frame.
        let firstInteriorFrame = Int((start * sampleRate + 1e-9).rounded(.down)) + 1
        let endFrame = Int((end * sampleRate - 1e-9).rounded(.up))
        let count = 2 + max(0, endFrame - firstInteriorFrame)
        let trigger = softZone + (1 - strength) * 0.08
        let limit = hardZone + (1 - strength) * 0.16
        // Below the default follow strength the user can deliberately keep
        // more of the authored framing. The default gets full travel at the
        // edges; stronger settings start panning closer to the centre.
        let travel = min(1, strength / ProjectSettings.defaultZoomFollowsCursor)
        var x = FramingAxis(), y = FramingAxis()
        var horizontal = EdgePan(), vertical = EdgePan()
        var bursts = BurstFraming()
        var previous = ZoomState()
        var startPointer: CGPoint?
        var movedDuringTransition = false
        var followSince: Double?
        var nextCut = 0, nextCue = 0, nextEdge = 0
        var active: [ZoomSegment] = []
        var result: [Sample] = []
        result.reserveCapacity(count + cutEdges.count)
        var previousTime = start
        var frame = 0
        while frame < count {
            let gridTime: Double
            if frame == 0 { gridTime = start }
            else if frame == count - 1 { gridTime = end }
            else { gridTime = Double(firstInteriorFrame + frame - 1) / sampleRate }
            let time = nextEdge < cutEdges.count ? min(gridTime, cutEdges[nextEdge]) : gridTime
            if time == gridTime { frame += 1 }
            while nextEdge < cutEdges.count, cutEdges[nextEdge] <= time { nextEdge += 1 }
            let dt = time - previousTime
            previousTime = time
            while nextCue < cues.count, cues[nextCue].start <= time {
                active.append(cues[nextCue])
                nextCue += 1
            }
            active.removeAll { $0.end < time }
            let (zoom, followSpeed, panTarget) = camera.evaluate(at: time)
            let crossedCut = nextCut < cuts.count && cuts[nextCut] <= time
            while nextCut < cuts.count, cuts[nextCut] <= time { nextCut += 1 }
            let available = cursorIsAvailable?(time) ?? true
            if crossedCut || !available || zoom.scale <= 1.001 {
                horizontal.finish(into: &result, axis: \.dx, travel: travel)
                vertical.finish(into: &result, axis: \.dy, travel: travel)
                x = FramingAxis(); y = FramingAxis(); startPointer = nil; movedDuringTransition = false; followSince = nil
            }
            if available && zoom.scale > 1.001 && !crossedCut {
                let half = 0.5 / zoom.scale
                let xBounds = (half - zoom.centerX)...(1 - half - zoom.centerX)
                let yBounds = (half - zoom.centerY)...(1 - half - zoom.centerY)
                let sampled = TimelineMath.cursorPosition(at: time, samples: cursor, interpolate: settings.cursorAnimation != .none)
                let pointer = sampled.flatMap { sourceCrop.croppedPoint(x: $0.x, y: $0.y) }
                let transitioning = zoom.progress < 0.999
                    || abs(zoom.centerX - previous.centerX) + abs(zoom.centerY - previous.centerY) > 0.00001
                if transitioning {
                    if startPointer == nil { startPointer = pointer }
                    if let startPointer, let pointer,
                       max(abs(pointer.x - startPointer.x), abs(pointer.y - startPointer.y)) > half * 0.10 {
                        movedDuringTransition = true
                    }
                } else {
                    startPointer = nil
                    movedDuringTransition = false
                }
                // A stationary pointer must not steer an authored entrance or
                // handoff. During an automatic move a traveling pointer can
                // already be leaving the shot before the entrance is complete.
                let automatic = !active.contains { $0.kind == .manual && $0.automaticEntrance == nil }
                let handoff = automatic && zoom.progress >= 0.999 && previous.progress >= 0.999
                    && (zoom.centerX != previous.centerX || zoom.centerY != previous.centerY)
                let followTransition = automatic && (movedDuringTransition || (handoff && (x.isFraming || y.isFraming)))
                if handoff, let pointer {
                    x.rebase(by: zoom.centerX - previous.centerX, pointer: pointer.x - zoom.centerX,
                             bounds: xBounds, travel: travel, following: followTransition)
                    y.rebase(by: zoom.centerY - previous.centerY, pointer: pointer.y - zoom.centerY,
                             bounds: yBounds, travel: travel, following: followTransition)
                }
                if transitioning && !followTransition {
                    followSince = nil
                    if automatic && zoom.scale < previous.scale && zoom.progress < previous.progress {
                        // Return the combined framing in proportion to the remaining
                        // pan room. Fading the offset separately can push a stationary
                        // pointer off-screen halfway through the zoom-out.
                        let room = (1 - 1 / zoom.scale) / (1 - 1 / previous.scale)
                        let cx = 0.5 + (previous.centerX + x.position - 0.5) * room
                        let cy = 0.5 + (previous.centerY + y.position - 0.5) * room
                        x.hold(at: (cx - zoom.centerX).clamped(to: xBounds))
                        y.hold(at: (cy - zoom.centerY).clamped(to: yBounds))
                    } else {
                        let release = zoom.scale < previous.scale
                            ? (zoom.scale - 1) / (previous.scale - 1)
                            : exp(-dt / 0.15)
                        x.hold(at: (x.position * release).clamped(to: xBounds))
                        y.hold(at: (y.position * release).clamped(to: yBounds))
                    }
                } else if let pointer {
                    if followSince == nil { followSince = time }
                    let engage = TimelineMath.smootherStep((time - (followSince ?? time)) / 0.10)
                    // A click pan already carries the lens to the pressed control.
                    // Resume normal tracking on axes that leave that destination,
                    // without accelerating the click itself or waiting for it to end.
                    func panTrigger(_ coordinate: Double, _ target: Double?) -> Double {
                        guard transitioning else { return trigger }
                        if handoff, travel == 1, let target,
                           abs(coordinate.clamped(to: half...(1 - half)) - target) > half * trigger {
                            return trigger
                        }
                        return limit - framingSlack
                    }
                    x.track((pointer.x - zoom.centerX) * travel, half: half, trigger: panTrigger(pointer.x, panTarget?.x), limit: limit,
                            bounds: xBounds, time: time, dt: dt * engage, speed: followSpeed)
                    y.track((pointer.y - zoom.centerY) * travel, half: half, trigger: panTrigger(pointer.y, panTarget?.y), limit: limit,
                            bounds: yBounds, time: time, dt: dt * engage, speed: followSpeed)
                } else {
                    // A cropped-out pointer supplies no evidence for a pending pan.
                    x.hold(at: x.position.clamped(to: xBounds))
                    y.hold(at: y.position.clamped(to: yBounds))
                    followSince = nil
                }
                if let pointer {
                    if travel == 1, zoom.scale > 1.05, !active.isEmpty,
                       active.allSatisfy({ $0.automaticEntrance != nil && $0.motionPreset == .classic }) {
                        bursts.append(index: result.count, pointer: pointer, zoom: zoom, speed: followSpeed)
                    }
                    var midpoint: CGPoint?
                    if travel == 1, !automatic, !transitioning, zoom.scale >= 2, dt > 0,
                       let middle = TimelineMath.cursorPosition(at: min(time, (time - dt / 2).nextUp), samples: cursor,
                                                                interpolate: settings.cursorAnimation != .none) {
                        midpoint = sourceCrop.croppedPoint(x: middle.x, y: middle.y)
                    }
                    horizontal.append(x, base: zoom.centerX, half: half, pointer: pointer.x, speed: followSpeed, midpoint: midpoint.map { Double($0.x) })
                    vertical.append(y, base: zoom.centerY, half: half, pointer: pointer.y, speed: followSpeed, midpoint: midpoint.map { Double($0.y) })
                } else {
                    horizontal.finish(into: &result, axis: \.dx, travel: travel)
                    vertical.finish(into: &result, axis: \.dy, travel: travel)
                }
            }
            result.append(Sample(time: time, dx: x.position, dy: y.position))
            previous = zoom
        }
        horizontal.finish(into: &result, axis: \.dx, travel: travel)
        vertical.finish(into: &result, axis: \.dy, travel: travel)
        bursts.apply(to: &result, cursor: cursor, crop: sourceCrop)
        return result
    }

    /// Linear interpolation of the precomputed offsets at `time`.
    public static func offset(at time: Double, samples: [Sample]) -> (dx: Double, dy: Double) {
        let frame = interpolated(at: time, samples: samples)
        return (frame.dx, frame.dy)
    }

    /// Resolve the final framing for both export and interactive seeking.
    public static func framedZoom(_ base: ZoomState, at time: Double, samples: [Sample]) -> ZoomState {
        guard base.scale > 1, !samples.isEmpty else { return base }
        let frame = interpolated(at: time, samples: samples)
        let half = min(0.5, 0.5 / base.scale + frame.extraHalf)
        var zoom = base
        if frame.extraHalf > 0 { zoom.scale = 0.5 / half }
        zoom.centerX = (base.centerX + frame.dx).clamped(to: half...(1 - half))
        zoom.centerY = (base.centerY + frame.dy).clamped(to: half...(1 - half))
        return zoom
    }

    private static func interpolated(at time: Double, samples: [Sample]) -> Sample {
        guard let first = samples.first else { return Sample(time: time, dx: 0, dy: 0) }
        if time <= first.time { return first }
        guard let last = samples.last, time < last.time else { return samples.last ?? first }
        var low = 0
        var high = samples.count - 1
        while low + 1 < high {
            let middle = (low + high) / 2
            if samples[middle].time <= time { low = middle } else { high = middle }
        }
        let lhs = samples[low]
        let rhs = samples[high]
        let fraction = ((time - lhs.time) / max(1e-9, rhs.time - lhs.time)).clamped(to: 0...1)
        var frame = Sample(time: time, dx: lhs.dx + (rhs.dx - lhs.dx) * fraction, dy: lhs.dy + (rhs.dy - lhs.dy) * fraction)
        frame.extraHalf = lhs.extraHalf + (rhs.extraHalf - lhs.extraHalf) * fraction
        return frame
    }
}
