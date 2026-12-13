import FocusStudioCore
import Foundation

/// The recorder sends move events, while imported traces may repeat the
/// same position at frame rate. Both must arrive before the action starts.
func cursorTimingFailures() -> [String] {
    var failures: [String] = []
    func expect(_ condition: Bool, _ message: String) {
        if !condition { failures.append("cursor timing: " + message) }
    }
    func point(_ path: [CursorSample], _ t: Double) -> CursorSample {
        TimelineMath.cursorPosition(at: t, samples: path)!
    }
    func finish(_ raw: [CursorSample], clicks: [ClickEvent] = [], sigma: Double = 0.085) -> [CursorSample] {
        CursorMotion.smoothedPath(samples: raw, clicks: clicks, sigma: sigma)
    }

    for hz in [30, 60, 120, 240] {
        func leg(_ start: Double, _ end: Double, _ x: Double, _ target: Double) -> [CursorSample] {
            let count = Int(((end - start) * Double(hz)).rounded())
            return (0...count).map { i in
                let u = Double(i) / Double(count)
                return CursorSample(time: start + (end - start) * u, x: x + (target - x) * u, y: 0.5, isDragging: false)
            }
        }

        let approach = leg(0, 0.4, 0.15, 0.8)
        let positions = [CursorAnimationStyle.smooth, .medium, .rapid].map {
            point(finish(approach, sigma: CursorMotion.smoothingSigma(for: $0)), 0.1).x
        }
        expect(positions[0] < positions[1] && positions[1] < positions[2], "response follows the selected style")
        for pause in [0.08, 0.12, 0.2, 0.24, 0.26] {
            let down = 0.4 + pause
            let click = ClickEvent(time: down, x: 0.8, y: 0.5, button: .left)
            let raw = approach + [
                CursorSample(time: down, x: 0.8, y: 0.5, isDragging: true),
                CursorSample(time: down + 0.06, x: 0.8, y: 0.5, isDragging: false)
            ]
            let path = finish(raw, clicks: [click])
            for t in [0.4, 0.4 + pause / 2, down] {
                expect(abs(point(path, t).x - 0.8) < 1e-9, "approach ends before mouse down at \(hz) Hz, pause \(pause)")
            }
        }

        // Either a one-pixel departure or a larger first step with the
        // same direction and speed as the next observation.
        let rate = Double(max(60, hz))
        for (step, duration) in [(0.001, 0.4), (0.9 / rate, 0.4), (3 / rate, 0.12)] {
            let dropdown = leg(0.6, 0.6 + duration, 0.5 + step, 0.86).map {
                CursorSample(time: $0.time, x: 0.8, y: $0.x, isDragging: false)
            }
            let menu = finish(approach + dropdown)
            for t in [0.4, 0.5, 0.58] {
                let p = point(menu, t)
                expect(hypot(p.x - 0.8, p.y - 0.5) < 1e-9, "unclicked menu corner survives at \(hz) Hz")
            }
            expect(point(menu, 0.64).y > 0.501, "the menu departure needs no click")
            expect(zip(menu, menu.dropFirst()).allSatisfy { $0.time < $1.time }, "pause boundaries stay ordered")
        }

        // A brief, deliberate visit leaves no click or hover to anchor it.
        // Exercise an isolated event burst and a trace with repeated rest samples.
        let visit = leg(1, 1.10, 0.14, 0.84) + leg(1.10, 1.20, 0.84, 0.14).dropFirst()
        let rests = Array(leg(0, 1, 0.14, 0.14).dropLast()) + visit + Array(leg(1.20, 2, 0.14, 0.14).dropFirst())
        let repeated = visit + visit.dropFirst().map {
            CursorSample(time: $0.time + 0.2, x: $0.x, y: $0.y, isDragging: false)
        }
        for raw in [visit, rests, repeated] {
            let path = finish(raw)
            expect(point(path, 1.10).x > 0.83, "a fast out-and-back must visit the far control at \(hz) Hz")
            expect(abs(point(path, 1.20).x - 0.14) < 0.001, "an unclicked return must settle on time")
        }
        expect(point(finish(repeated), 1.30).x > 0.83, "a second fast visit must not erase the first")
        var spike = visit
        for i in spike.indices where i != spike.count / 2 { spike[i].x = 0.14 }
        expect(finish(spike).allSatisfy { $0.x < 0.27 }, "a single input spike is not a visit")

        let dense = leg(0, 1.1, 0.5, 0.5) + leg(1.1, 1.75, 0.5, 0.6).dropFirst() + leg(1.75, 2.2, 0.6, 0.6).dropFirst()
        let stopped = finish(dense, clicks: [.init(time: 0.1, x: 0.5, y: 0.5, button: .left)])
        expect(abs(point(stopped, 1.1).x - 0.5) < 1e-9 && abs(point(stopped, 1.75).x - 0.6) < 1e-9,
               "a small first or last step cannot erase a dense pause at \(hz) Hz")

        // The long final adjustment should not slow down the preceding sweep.
        let paced = leg(0, 0.23, 0.15, 0.77) + leg(0.23, 0.61, 0.77, 0.8).dropFirst()
        for reverse in [false, true] {
            let raw = reverse ? paced.reversed().map {
                CursorSample(time: 0.61 - $0.time, x: $0.x, y: $0.y, isDragging: false)
            } : paced
            let path = finish(raw)
            let arrival = reverse ? 0.38 : 0.23
            expect(abs(point(path, arrival).x - 0.77) < 0.06, "fast sweep and fine alignment at \(hz) Hz, reversed \(reverse)")
            expect(zip(path, path.dropFirst()).allSatisfy { a, b in
                a.time < b.time && (reverse ? b.x <= a.x + 1e-10 : b.x >= a.x - 1e-10)
            }, "pace adaptation cannot rewind the arrow")
        }
    }

    let slow = (0...10).map { i in
        CursorSample(time: Double(i) * 0.15, x: 0.5 + Double(i) * 0.002, y: 0.5, isDragging: false)
    }
    let adjustment = finish(slow)
    for i in 1..<30 {
        let t = Double(i) * 0.05
        expect(abs(point(adjustment, t).x - point(slow, t).x) < 1e-6, "low-rate steady motion is not a chain of stops")
    }
    return failures
}
