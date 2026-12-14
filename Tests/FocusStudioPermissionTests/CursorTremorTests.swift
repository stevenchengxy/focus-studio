import FocusStudioCore
import Foundation

/// Isolate hand tremor from camera motion. Coordinates are fractions of the
/// recording, so a 0.006 vertical wobble spans 39 px at 3× on a 1080p export.
func cursorTremorFailures() -> [String] {
    var failures: [String] = []
    func expect(_ condition: Bool, _ message: String) {
        if !condition { failures.append("cursor tremor: " + message) }
    }
    func finish(_ raw: [CursorSample], _ style: CursorAnimationStyle = .smooth,
                clicks: [ClickEvent] = []) -> [CursorSample] {
        CursorMotion.smoothedPath(samples: raw, clicks: clicks, sigma: CursorMotion.smoothingSigma(for: style))
    }
    func at(_ path: [CursorSample], _ time: Double) -> CursorSample {
        TimelineMath.cursorPosition(at: time, samples: path)!
    }
    func spread(_ path: [CursorSample]) -> Double {
        let xs = path.map(\.x), ys = path.map(\.y)
        return hypot(xs.max()! - xs.min()!, ys.max()! - ys.min()!)
    }

    for hz in [30, 60, 120, 240] {
        func samples(_ seconds: Int, _ body: (Double) -> CursorSample) -> [CursorSample] {
            (0...(seconds * hz)).map { body(Double($0) / Double(hz)) }
        }

        // Corrections on a single target must not become a sequence of visits.
        let wobble = samples(2) { t in
            .init(time: t, x: 0.5 + 0.025 * sin(5 * .pi * t), y: 0.5 + 0.004 * sin(7 * .pi * t), isDragging: false)
        }
        expect(spread(finish(wobble)) < 0.001, "repeated nearby reversals at \(hz) Hz")
        expect(spread(finish(wobble, .medium)) > 0.03, "lighter smoothing keeps the route available")
        expect(finish(wobble, .none) == wobble, "raw playback stays exact")
        var drag = wobble
        for i in drag.indices { drag[i].isDragging = true }
        expect(finish(drag) == drag, "a drag with identical geometry is protected")
        var legacy = wobble
        for i in legacy.indices { legacy[i].isDragging = nil }
        expect(spread(finish(legacy)) > 0.01, "unknown button state does not authorize path replacement")

        let press = ClickEvent(time: 0.913, x: 0.519, y: 0.498, button: .left)
        let pressed = at(finish(wobble, clicks: [press]), press.time)
        expect(pressed.x == press.x && pressed.y == press.y, "a nearby off-grid click stays pinned")

        let nudge = samples(1) { t in
            .init(time: t, x: 0.5 + 0.005 * t, y: 0.5 + 0.004 * sin(6 * .pi * t), isDragging: false)
        }
        expect(finish(nudge).allSatisfy {
            abs($0.x - 0.5 - 0.005 * $0.time) < 0.0002 && abs($0.y - 0.5) < 0.0002
        }, "fine horizontal adjustment survives vertical shake at \(hz) Hz")

        for speed in [0.0, 0.003] {
            let slow = samples(6) { t in
                .init(time: t, x: 0.35 + speed * t + 0.008 * sin(5 * .pi * t),
                      y: 0.5 + 0.005 * sin(7 * .pi * t), isDragging: false)
            }
            expect(finish(slow).allSatisfy { abs($0.x - 0.35 - speed * $0.time) < 0.0002 },
                   "no steps between successive hover windows at \(hz) Hz")
        }

        // A long sweep is allowed to change speed and cross a link. Removing
        // ripple must neither retime the gesture nor disturb the cursor kind.
        let sweep = samples(3) { t in
            .init(time: t, x: 0.5 - 0.3 * cos(.pi * t / 3), y: 0.5 + 0.006 * sin(6 * .pi * t),
                  cursorKind: (0.6..<1.2).contains(t) ? .pointingHand : .arrow, isDragging: false)
        }
        let path = finish(sweep)
        expect(path.allSatisfy { abs($0.y - 0.5) * 3 * 1080 < 1 }, "3× lateral shake below one pixel")
        expect(abs(at(path, 0.75).x - at(sweep, 0.75).x) < 0.005 && at(path, 0.75).cursorKind == .pointingHand,
               "eased arrival and shape survive at \(hz) Hz")
        expect(zip(path, path.dropFirst()).allSatisfy { $0.x <= $1.x && $0.time < $1.time }, "no rewinds")

        let stop = samples(3) { t in
            if t < 0.5 { return .init(time: t, x: 0.2 + 0.6 * t, y: 0.5, isDragging: false) }
            if t > 2.5 { return .init(time: t, x: 0.5, y: 0.5 + 0.6 * (t - 2.5), isDragging: false) }
            return .init(time: t, x: 0.5 + 0.008 * sin(5 * .pi * (t - 0.5)),
                         y: 0.5 + 0.005 * sin(7 * .pi * (t - 0.5)), cursorKind: .pointingHand, isDragging: false)
        }
        let held = finish(stop)
        expect(spread(held.filter { (0.7...2.3).contains($0.time) }) < 0.001, "noisy hover between two moves at \(hz) Hz")
        expect(at(held, 0.25).x < 0.38 && at(held, 2.75).y > 0.62, "both unclicked legs remain visible")
        let click = ClickEvent(time: 2.5, x: 0.501, y: 0.5, button: .left)
        // A physical press can end the cluster one sample before the click.
        for heldButton in [false, true] {
            var recorded = stop
            recorded[Int(click.time * Double(hz))].isDragging = heldButton
            let anchored = finish(recorded, clicks: [click])
            expect(anchored.filter { (0.7...2.5).contains($0.time) }.allSatisfy {
                abs($0.x - click.x) < 0.0002 && abs($0.y - click.y) < 0.0002
            }, "a stable hover cannot creep into a nearby click at \(hz) Hz")
        }
    }
    return failures
}
