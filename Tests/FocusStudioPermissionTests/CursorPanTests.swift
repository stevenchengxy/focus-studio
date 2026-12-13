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
            let offset = CursorFollow.offset(at: time, samples: follow)
            let center = base.centerX + offset.dx
            let x = TimelineMath.cursorPosition(at: time, samples: cursor)!.x
            if abs(x - center) * base.scale > 0.5 {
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
    return failures
}
