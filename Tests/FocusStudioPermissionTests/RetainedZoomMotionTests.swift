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
        return []
    } catch {
        return ["Retained camera fixture failed: \(error)"]
    }
}
