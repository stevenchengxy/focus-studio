import FocusStudioCore
import Foundation

func zoomFocusPointEditFailures() -> [String] {
    var failures: [String] = []
    func expect(_ condition: Bool, _ message: String) {
        if !condition { failures.append(message) }
    }
    var source = ZoomAutomaticSource(start: 1, targetX: 0.125, targetY: 0.125)
    source.focusPoints = [
        .init(offset: 1, x: 0.375, y: 0.625),
        .init(offset: 3, x: 0.875, y: 0.5),
        .init(offset: 5, x: 0.625, y: 0.625)
    ]
    let cue = ZoomSegment(start: 1, end: 8, targetX: source.targetX, targetY: source.targetY,
                          scale: 2, automaticSource: source)
    let project = RecordingProject(title: "Zoom cuts", sourceVideoPath: "/source.mov",
                                   duration: 9, sourceWidth: 960, sourceHeight: 540, zoomSegments: [cue])
    func edited(_ edit: ZoomTimingEdit) -> ZoomSegment {
        ZoomTiming.applying(edit, to: cue, projectDuration: 12, settings: project.settings)
    }
    let moved = edited(.move(2))
    expect(moved.start == 2 && moved.kind == .manual && moved.automaticSource?.retainedZoomEntrance == nil
           && moved.automaticSource?.focusPoints == source.focusPoints,
           "Moving one zoom carries all its pans without linking to the previous automatic shot")
    expect(TimelineMath.zoomState(at: 6.7, segments: [moved], settings: project.settings).centerX > 0.7,
           "A manually moved zoom still visits its later targets")
    let left = edited(.start(3))
    expect(left.targetX == 0.375 && left.automaticSource?.focusPoints?.map { $0.offset } == [1, 3],
           "A left trim changes the anchor and keeps the surviving pans at their original times")
    let short = edited(.end(3))
    let restored = ZoomTiming.applying(.end(8), to: short, projectDuration: 12, settings: project.settings)
    expect(restored.automaticSource?.focusPoints == source.focusPoints,
           "Extending the right edge restores hidden pivots")
    var fixed = moved
    fixed.targetX = 0.4
    ZoomTiming.adjustFocusPath(&fixed, from: moved, explicitTarget: true)
    expect(fixed.automaticSource?.focusPoints == nil && fixed.targetX == 0.4,
           "An explicit focus edit takes precedence over recorded pivots")
    let duplicate = ZoomTiming.duplicate(cue, projectDuration: 20)
    expect(duplicate?.id != cue.id && duplicate?.start == cue.end
           && duplicate?.automaticSource?.focusPoints == source.focusPoints
           && duplicate?.automaticSource?.clickIDs == [] && duplicate?.automaticSource?.typingActivity == [],
           "A duplicate copies the pan path without suppressing regeneration of any captured clicks")
    do {
        let ranges = [DemoKeepRange(start: 0, end: 2), DemoKeepRange(start: 3, end: 7)]
        let edit = try DemoTimelineEdit(keepRanges: ranges, sourceDuration: project.duration)
        let cut = edit.remap(project, sourceVideoPath: "/cut.mov")
        let decoded = try JSONDecoder().decode(RecordingProject.self, from: JSONEncoder().encode(cut))
        let expected: [ZoomFocusPoint] = [.init(offset: 1, x: 0.875, y: 0.5), .init(offset: 3, x: 0.625, y: 0.625)]
        expect(decoded.zoomSegments.count == 2 && decoded.zoomSegments.first?.automaticSource?.focusPoints == nil,
               "A pivot on an outgoing cut must not play in the earlier shot")
        expect(decoded.zoomSegments.last?.targetX == 0.375 && decoded.zoomSegments.last?.targetY == 0.625
               && decoded.zoomSegments.last?.automaticSource?.focusPoints == expected,
               "A cut inside a multi-click zoom retains the current focus and rebases future pivots after reload")

        let timeline = try DemoVideoTimeline(project: project)
        let clipID = timeline.clips[0].id
        let trim = try timeline.applying(.trim(clipID: clipID, sourceStart: 3, sourceEnd: 7), to: project)
        expect(trim.zoomSegments.first?.targetX == 0.375 && trim.zoomSegments.first?.automaticSource?.focusPoints == expected,
               "Interactive trimming uses the same camera targets as a cut-only edit")
        let split = try timeline.applying(.split(clipID: clipID, at: 4), to: project)
        expect(split.zoomSegments.count == 2 && split.zoomSegments.first?.automaticSource?.focusPoints?.count == 1
               && split.zoomSegments.last?.targetX == 0.875
               && split.zoomSegments.last?.automaticSource?.focusPoints == [.init(offset: 2, x: 0.625, y: 0.625)],
               "A pivot exactly at a split becomes the incoming anchor without a duplicate pan")
        for frame in 0...480 {
            let time = Double(frame) / 60
            let a = TimelineMath.zoomState(at: time, segments: project.zoomSegments, settings: project.settings)
            let b = TimelineMath.zoomState(at: time, segments: split.zoomSegments, settings: split.settings)
            if abs(a.scale - b.scale) + abs(a.centerX - b.centerX) + abs(a.centerY - b.centerY) > 1e-8 {
                failures.append("Splitting at a pivot changed the rendered camera at \(time)s")
                break
            }
        }
        var tied = project
        tied.zoomSegments[0].automaticSource?.focusPoints = [.init(offset: 0, x: 0.75, y: 0.5)]
        let intact = edit.remap(tied, sourceVideoPath: "/tied.mov")
        expect(intact.zoomSegments.first?.targetX == cue.targetX
               && intact.zoomSegments.first?.automaticSource?.focusPoints == tied.zoomSegments[0].automaticSource?.focusPoints,
               "An untrimmed entrance retains the order of clicks clamped to the same frame")
    } catch { failures.append("Zoom focus edit fixture failed: \(error)") }

    let crop = SourceCropInsets(top: 0.25, leading: 0.25, trailing: 0.25)
    let rendered = crop.croppedZoomSegment(cue)
    expect(crop.croppedZoomSegment(moved)?.automaticSource?.focusPoints == rendered?.automaticSource?.focusPoints,
           "Manually authored pans continue to use cropped source coordinates")
    expect(rendered?.start == 2 && rendered?.targetX == 0.25 && rendered?.targetY == 0.5
           && rendered?.automaticSource?.focusPoints == [.init(offset: 4, x: 0.75, y: 0.5)],
           "Only visible clicks drive the camera and all retained coordinates use the crop frame")
    expect(SourceCropInsets(top: 0.75).croppedZoomSegment(cue) == nil,
           "A completely cropped click group cannot create a camera move")
    return failures
}
