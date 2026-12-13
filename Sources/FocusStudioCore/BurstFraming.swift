import Foundation

extension CursorFollow {
    /// At high magnification a fast crossing can require several screens of pan
    /// per second. Give nearby crossings a common frame during offline planning.
    struct BurstFraming {
        private struct Frame {
            let index: Int
            let pointer: CGPoint
            let base: CGPoint
            let half: Double
            let speed: Double
        }
        private var frames: [Frame] = []

        mutating func append(index: Int, pointer: CGPoint, zoom: ZoomState, speed: Double) {
            frames.append(Frame(index: index, pointer: pointer, base: CGPoint(x: zoom.centerX, y: zoom.centerY),
                                half: 0.5 / zoom.scale, speed: speed))
        }

        func apply(to samples: inout [Sample], cursor: [CursorSample], crop: SourceCropInsets) {
            var pointerIndex = 0
            var start = 0
            while start < frames.count {
                var end = start + 1
                while end < frames.count && frames[end].index == frames[end - 1].index + 1 { end += 1 }
                frameShot(start..<end, samples: &samples, cursor: cursor, crop: crop, pointerIndex: &pointerIndex)
                start = end
            }
        }

        private func frameShot(_ shot: Range<Int>, samples: inout [Sample], cursor: [CursorSample],
                               crop: SourceCropInsets, pointerIndex: inout Int) {
            let window = Int(0.15 * sampleRate)
            guard shot.count > 2 * window else { return }
            let padding = window / 2
            func ease(_ seconds: Double, at i: Int) -> Int {
                let pace = sqrt(ProjectSettings.defaultZoomFollowSpeed / frames[i].speed)
                return max(2 * window, Int((seconds * sampleRate * pace).rounded()))
            }
            func opening(at i: Int) -> Int { ease(0.50, at: i) }
            func closing(at i: Int) -> Int { ease(0.62, at: i) }
            var bursts: [ClosedRange<Int>] = []
            // Inspect several durations. With a single lag, a rapid out-and-
            // back can land exactly on its origin at every measurement.
            for i in (shot.lowerBound + 3)..<shot.upperBound where frames[i].half <= 0.25 {
                let point = frames[i].pointer
                let earliest = max(shot.lowerBound, i - window)
                guard let start = (earliest...(i - 3)).first(where: { j in
                    guard frames[j].half <= 0.25 else { return false }
                    let previous = frames[j].pointer
                    let distance = max(abs(point.x - previous.x), abs(point.y - previous.y))
                    let threshold = max(0.61, Double(i - j) / Double(window))
                    guard distance > threshold * 2 * frames[i].half else { return false }
                    // Reject isolated jumps and unrelated changes on the other axis.
                    let mid = frames[(i + j) / 2].pointer
                    let progress = abs(point.x - previous.x) == distance
                        ? (mid.x - previous.x) / (point.x - previous.x)
                        : (mid.y - previous.y) / (point.y - previous.y)
                    return (0.10...0.90).contains(progress)
                }) else { continue }
                // Do not restore full zoom just to immediately open it again.
                // Require room for both ramps and a readable stop in between.
                if let last = bursts.last {
                    let ramps = closing(at: last.upperBound) + opening(at: start)
                    let rest = start - last.upperBound - 2 * padding - ramps
                    if rest < Int(0.32 * sampleRate) {
                        bursts[bursts.count - 1] = min(last.lowerBound, start)...i
                        continue
                    }
                }
                bursts.append(start...i)
            }

            for burst in bursts {
                let start = max(shot.lowerBound, burst.lowerBound - padding)
                let end = min(shot.upperBound - 1, burst.upperBound + padding)
                var low = frames[start].pointer, high = low
                func include(_ point: CGPoint) {
                    low.x = min(low.x, point.x)
                    low.y = min(low.y, point.y)
                    high.x = max(high.x, point.x)
                    high.y = max(high.y, point.y)
                }
                for i in start...end { include(frames[i].pointer) }
                // A turn or click can fall between camera ticks. The pointer
                // path is monotone between its own samples, so include those
                // extrema too, without rescanning the recording per burst.
                let firstTime = samples[frames[start].index].time
                let lastTime = samples[frames[end].index].time
                while pointerIndex < cursor.count, cursor[pointerIndex].time <= lastTime {
                    let sample = cursor[pointerIndex]
                    if sample.time >= firstTime, let point = crop.croppedPoint(x: sample.x, y: sample.y) {
                        include(point)
                    }
                    pointerIndex += 1
                }
                // Leave breathing room on each side. Both axes share a lens.
                let half = min(0.5, max(high.x - low.x, high.y - low.y) / (2 * 0.86))
                let center = CGPoint(x: ((low.x + high.x) / 2).clamped(to: half...(1 - half)),
                                     y: ((low.y + high.y) / 2).clamped(to: half...(1 - half)))
                let lead = opening(at: burst.lowerBound)
                let tail = closing(at: burst.upperBound)
                // At a cut the ramp can extend into the burst, but it must
                // never borrow frames or pointer samples from the other shot.
                let enter = max(shot.lowerBound, start - lead)
                let leave = min(shot.upperBound - 1, end + tail)
                let rise = Double(max(2 * window, start - enter))
                let fall = Double(max(2 * window, leave - end))
                for i in enter...leave {
                    let frame = frames[i]
                    let phase = min(Double(i - enter) / rise, Double(leave - i) / fall)
                    // Ease in log magnification so opening the shot feels as
                    // gradual as closing it. Join an authored ramp continuously.
                    let ratio = half / frame.half
                    let eased = TimelineMath.smootherStep(phase) * TimelineMath.smootherStep((ratio - 0.7) / 0.25)
                    let w = ratio > 1.000001 ? expm1(eased * log(ratio)) / (ratio - 1) : eased
                    let index = frame.index
                    // Both the viewport edges and the cursor containment
                    // constraints are linear in centre and half-width, not zoom.
                    samples[index].extraHalf = w * max(0, half - frame.half)
                    func blend(_ base: Double, _ delta: Double, _ target: Double, _ pointer: Double) -> Double {
                        // During approach and release the pointer can already
                        // lie beyond the captured excursion. Keep it visible.
                        let margin = half * 0.94
                        let wide = target.clamped(to: (pointer - margin)...(pointer + margin))
                            .clamped(to: half...(1 - half))
                        return delta + w * (wide - base - delta)
                    }
                    // A horizontal flick must not pull a vertical pan towards
                    // an unrelated resting point (and conversely).
                    let oldX = frame.base.x + samples[index].dx
                    let oldY = frame.base.y + samples[index].dy
                    let x = high.x - low.x < half * 0.1 ? oldX : center.x
                    let y = high.y - low.y < half * 0.1 ? oldY : center.y
                    samples[index].dx = blend(frame.base.x, samples[index].dx, x, frame.pointer.x)
                    samples[index].dy = blend(frame.base.y, samples[index].dy, y, frame.pointer.y)
                }
            }
        }
    }
}
