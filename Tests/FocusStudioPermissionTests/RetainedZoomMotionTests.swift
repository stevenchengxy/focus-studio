import FocusStudioCore
import Foundation

func retainedZoomMotionFailures() -> [String] {
    var settings = ProjectSettings()
    settings.zoomEaseIn = 0.85
    settings.zoomEaseOut = 0.35
    let zooms = [
        ZoomSegment(start: 0, end: 1.3, targetX: 0.32, targetY: 0.45, scale: 2),
        ZoomSegment(start: 1.05, end: 3.4, targetX: 0.65, targetY: 0.5, scale: 2),
        ZoomSegment(start: 2.2, end: 4.3, targetX: 0.42, targetY: 0.5, scale: 1.6, zoomEaseIn: 0.5)
    ]
    let original = RecordingProject(title: "Camera continuity", sourceVideoPath: "/fixture.mp4",
                                   duration: 8, sourceWidth: 960, sourceHeight: 540, zoomSegments: zooms, settings: settings)
    do {
        let keep = try DemoTimelineEdit(keepRanges: [.init(start: 0, end: 8)], sourceDuration: 8)
        let full = keep.remap(original, sourceVideoPath: "/edit.mp4")
        let trimmed = try DemoTimelineEdit(keepRanges: [.init(start: 0, end: 5), .init(start: 6, end: 8)],
                                            sourceDuration: 8).remap(full, sourceVideoPath: "/trim.mp4")
        let timeline = try DemoVideoTimeline(project: original)
        let split = try timeline.applying(.split(clipID: timeline.clips[0].id, at: 6), to: original)
        let reopened = try JSONDecoder().decode(RecordingProject.self, from: JSONEncoder().encode(full))
        for project in [full, trimmed, split, reopened] {
            guard project.zoomSegments.allSatisfy({ $0.kind == .manual }),
                  project.zoomSegments.map({ $0.automaticSource?.retainedZoomEntrance }) == [.inherited, .inherited, .explicit] else {
                return ["A derived timeline must freeze automatic cues while retaining their camera ownership."]
            }
            for frame in 0...520 {
                let time = Double(frame) / 120
                let a = TimelineMath.zoomState(at: time, segments: original.zoomSegments, settings: settings)
                let b = TimelineMath.zoomState(at: time, segments: project.zoomSegments, settings: project.settings,
                                               discontinuities: project.editCutTimes ?? [])
                guard abs(a.scale - b.scale) < 1e-8, abs(a.centerX - b.centerX) < 1e-8,
                      abs(a.centerY - b.centerY) < 1e-8 else {
                    return ["The retained camera changed at \(time)s after an edit outside its shot."]
                }
            }
        }
        let authored = ZoomTiming.applying(.move(1.2), to: full.zoomSegments[1], projectDuration: 8, settings: settings)
        guard authored.kind == .manual, authored.automaticSource?.retainedZoomEntrance == nil else {
            return ["Explicitly moving a retained zoom must give the user independent control."]
        }
        var genuine = original
        genuine.zoomSegments = [authored, ZoomSegment(start: 3, end: 4, targetX: 0.5, targetY: 0.5, scale: 2, isInstant: true)]
        let authoredCut = keep.remap(genuine, sourceVideoPath: "/authored.mp4")
        guard authoredCut.zoomSegments.allSatisfy({ $0.automaticSource?.retainedZoomEntrance == nil }) else {
            return ["A derived timeline must keep a user's authored or instant cue independent."]
        }
        // A real geometry change exactly on a video split must still break
        // continuity. Each piece owns only its side's recorded click.
        var traced = original
        let left = InteractionEvent(sequence: 0, time: 1, kind: .click, x: 0.35, y: 0.5)
        let right = InteractionEvent(sequence: 1, time: 3, kind: .click, x: 0.8, y: 0.5, geometryGeneration: 1)
        traced.interactionTrace = InteractionTrace(sessionID: UUID(), source: .execution, events: [left, right])
        var crossing = ZoomSegment(start: 0.5, end: 5, targetX: 0.35, targetY: 0.5, scale: 2)
        crossing.automaticSource = .init(start: 0.5, targetX: 0.35, targetY: 0.5, clickIDs: [left.id, right.id])
        traced.zoomSegments = [crossing]
        let mapped = try timeline.applying(.split(clipID: traced.id, at: 3), to: traced)
        guard mapped.interactionTrace?.resolved(duration: mapped.duration).discontinuityTimes.contains(3) == true,
              mapped.zoomSegments.map({ $0.automaticSource?.clickIDs }) == [[left.id], [right.id]] else {
            return ["A split must preserve changes in recording geometry and assign each click exactly once."]
        }
        for kind in [ZoomKind.automatic, .manual] {
            var source = original
            source.zoomSegments = [.init(start: 0.5, end: 5.5, targetX: 0.75, targetY: 0.3, scale: 2, kind: kind)]
            source.cursorSamples = [.init(time: 2.8, x: 0.4, y: 0.3), .init(time: 3.2, x: 0.8, y: 0.3)]
            let first = try DemoVideoTimeline(project: source).applying(.split(clipID: source.id, at: 3), to: source)
            let again = try DemoVideoTimeline(project: first).applying(.split(clipID: source.id, at: 0.8), to: first)
            let saved = try JSONDecoder().decode(RecordingProject.self, from: JSONEncoder().encode(again))
            guard saved.zoomSegments.count == 3, Set(saved.zoomSegments.map(\.id)).count == 3,
                  !saved.cursorSamples.contains(where: { abs($0.time - 3) < 1e-5 }) else {
                return ["Splitting a video must preserve independently editable zoom pieces and the cursor trajectory."]
            }
            func state(_ project: RecordingProject, _ time: Double) -> ZoomState {
                TimelineMath.zoomState(at: time, segments: project.zoomSegments, settings: settings,
                                       discontinuities: project.editCutTimes ?? [])
            }
            let derived = keep.remap(saved, sourceVideoPath: "/recut.mp4")
            for project in [saved, derived] {
                for frame in 0...660 {
                    let time = Double(frame) / 120
                    let a = state(source, time), b = state(project, time)
                    guard abs(a.scale - b.scale) < 1e-8, abs(a.centerX - b.centerX) < 1e-8,
                          abs(a.centerY - b.centerY) < 1e-8 else {
                        return ["A video split restarted a \(kind) camera move at \(time)s."]
                    }
                }
            }
            if kind == .manual {
                var regenerated = derived
                let click = ClickEvent(time: 2, x: 0.75, y: 0.3, button: .left)
                regenerated.clickEvents = [click]
                TimelineMath.regenerateAutomaticZoomSegments(in: &regenerated)
                guard regenerated.zoomSegments.contains(where: {
                    $0.kind == .automatic && $0.automaticSource?.clickIDs == [click.id]
                }) else { return ["A split manual cue must not suppress unrelated automatic camera moves."] }
            }
            var edited = first
            edited.zoomSegments[1].zoomFollowSpeed = 0.25
            let two = try DemoVideoTimeline(project: first)
            let cut = try two.applying(.trim(clipID: two.clips[1].id, sourceStart: 3.5, sourceEnd: 8), to: first)
            let three = try DemoVideoTimeline(project: saved)
            let deleted = try three.applying(.delete(clipID: three.clips[1].id), to: saved)
            let moved = try three.applying(.move(clipID: three.clips[1].id, toIndex: 2), to: saved)
            guard state(edited, 3).scale == 1, state(cut, 3).scale == 1,
                  state(deleted, 0.8).scale == 1, state(moved, 0.8).scale == 1 else {
                return ["A camera move was incorrectly joined across an edit, trim, deletion or reorder."]
            }
        }
        return []
    } catch {
        return ["Retained camera fixture failed: \(error)"]
    }
}
