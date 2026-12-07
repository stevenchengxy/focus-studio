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
    return failures
}
