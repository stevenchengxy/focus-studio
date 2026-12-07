@preconcurrency import AVFoundation
import FocusStudioCore
import Foundation

extension FocusStudioE2E {
    static func validateZoomHandoff(outputDirectory: URL) async throws {
        var spec = SyntheticVideoSpecification()
        spec.duration = 14.5
        spec.includesAudio = false
        spec.stationaryCard = true
        spec.stationaryCardCutTime = 11.25
        let source = outputDirectory.appendingPathComponent("zoom-handoff-source.mp4")
        if FileManager.default.fileExists(atPath: source.path) { try FileManager.default.removeItem(at: source) }
        try await SyntheticGridVideoWriter.write(spec, to: source)
        try await measureClickBurstAndFollow(source: source, spec: spec, outputDirectory: outputDirectory)
        try await measureZoomHandoff(source: source, spec: spec, outputDirectory: outputDirectory)
    }

    private struct Landmark {
        let center: Double
        let width: Double

        init(frame: CGImage) throws {
            // The stationary card has a single violet title. Keep native horizontal
            // resolution and compress vertical rows, since the title also moves up or
            // down as the camera magnifies it. Its width measures zoom independently of pan.
            let rows = 96
            let pixels = sampledPixels(frame, width: frame.width, height: rows)
            var widest: Range<Int> = 0..<0
            for y in (rows / 2)..<rows {
                let row = y * frame.width * 4
                var first: Int?
                for x in 0..<frame.width {
                    let i = row + x * 4
                    let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
                    if b > 150 && b > r + 55 && b > g + 65 {
                        if first == nil { first = x }
                    } else if let start = first {
                        if x - start > widest.count { widest = start..<x }
                        first = nil
                    }
                }
            }
            guard widest.count > 60 else {
                throw E2EError.assertionFailed("The stationary zoom landmark is missing from the rendered frame.")
            }
            center = Double(widest.lowerBound + widest.upperBound - 1) / 2
            width = Double(widest.count)
        }
    }

    private static func horizontalMotion(_ frames: ArraySlice<Landmark>) -> (step: Double, acceleration: Double) {
        let steps = zip(frames, frames.dropFirst()).map { $1.center - $0.center }
        let acceleration = zip(steps, steps.dropFirst()).map { abs($1 - $0) }.max() ?? 0
        return (steps.map { abs($0) }.max() ?? 0, acceleration)
    }

    private static func landmarkSettings(_ spec: SyntheticVideoSpecification) -> ProjectSettings {
        var settings = ProjectSettings()
        settings.frameRate = spec.frameRate
        settings.exportWidth = spec.width
        settings.backgroundStyle = .solid
        settings.backgroundColor = "#181818"
        settings.padding = 0
        settings.cornerRadius = 0
        settings.motionBlur = 0
        settings.showClickRing = false
        settings.zoomScale = 2
        return settings
    }

    private static func renderLandmarks(
        _ project: RecordingProject, name: String, outputDirectory: URL
    ) async throws -> (frames: [Landmark], centerMismatch: Double, widthMismatch: Double) {
        let fps = project.settings.frameRate
        let preview = makeImageGenerator(for: try await ProjectVideoRenderer.prepare(project: project))
        let movie = outputDirectory.appendingPathComponent("\(name).mp4")
        _ = try await ProjectVideoRenderer.export(project: project, to: movie)
        let exported = AVAssetImageGenerator(asset: AVURLAsset(url: movie))
        exported.requestedTimeToleranceBefore = .zero
        exported.requestedTimeToleranceAfter = .zero
        var frames: [Landmark] = []
        var centerMismatch = 0.0, widthMismatch = 0.0
        var csv = "frame,previewCenter,exportCenter,previewWidth,exportWidth\n"
        for index in 0..<Int(project.duration * Double(fps)) {
            let time = CMTime(value: Int64(index), timescale: Int32(fps))
            let p = try Landmark(frame: try await preview.image(at: time).image)
            let e = try Landmark(frame: try await exported.image(at: time).image)
            frames.append(e)
            centerMismatch = max(centerMismatch, abs(p.center - e.center))
            widthMismatch = max(widthMismatch, abs(p.width - e.width))
            csv += "\(index),\(p.center),\(e.center),\(p.width),\(e.width)\n"
        }
        try csv.write(to: outputDirectory.appendingPathComponent("\(name).csv"), atomically: true, encoding: .utf8)

        guard centerMismatch <= 2, widthMismatch <= 3 else {
            throw E2EError.assertionFailed("The editor composition and exported MP4 camera poses diverge for \(name).")
        }
        return (frames, centerMismatch, widthMismatch)
    }

    private static func measureClickBurstAndFollow(
        source: URL, spec: SyntheticVideoSpecification, outputDirectory: URL
    ) async throws {
        let settings = landmarkSettings(spec)
        let clicks = [0.39, 0.52, 0.44, 0.56, 0.61].enumerated().map { index, x in
            ClickEvent(time: 0.55 + Double(index) * 0.2, x: x, y: 0.5, button: .left)
        }
        let cues = TimelineMath.generateZoomSegments(from: clicks, duration: spec.duration, settings: settings)

        // A separate, centered shot. No more clicks: a moderate pointer sweep
        // must move the picture before the pointer stops, in both directions.
        let held = ZoomSegment(start: 5, end: 11.25, targetX: 0.5, targetY: 0.5, scale: 2)
        let keys = clicks.map { ($0.time, $0.x) } + [
            (4.7, 0.61), (5, 0.5), (6.1, 0.5), (6.9, 0.62), (8.1, 0.62), (9.3, 0.38)
        ]
        let samples = (0...Int(spec.duration * 60)).map { i -> CursorSample in
            let time = Double(i) / 60
            var x = keys[0].1
            for (a, b) in zip(keys, keys.dropFirst()) where time > a.0 {
                x = a.1 + (b.1 - a.1) * min(1, (time - a.0) / (b.0 - a.0))
            }
            if (7.45...8.05).contains(time) { x += 0.002 * sin(45 * time) }
            return CursorSample(time: time, x: x, y: 0.5, isDragging: false)
        }
        let project = RecordingProject(title: "Click burst and continuous pointer", sourceVideoPath: source.path,
                                       duration: spec.duration, sourceWidth: spec.width, sourceHeight: spec.height,
                                       cursorSamples: samples, clickEvents: clicks,
                                       zoomSegments: cues + [held], settings: settings)
        let restored = try JSONDecoder().decode(RecordingProject.self, from: JSONEncoder().encode(project))
        let (frames, centerMismatch, widthMismatch) = try await renderLandmarks(
            restored, name: "zoom-click-follow", outputDirectory: outputDirectory
        )
        func frame(_ time: Double) -> Int { Int((time * Double(spec.frameRate)).rounded()) }
        let center = frames[frame(6)].center
        let right = frames[frame(7.5)].center
        let left = frames[frame(10)].center
        let drift = frames[frame(7.5)...frame(8)].map(\.center)
        let jitter = drift.max()! - drift.min()!
        let out = center - frames[frame(6.8)].center
        let back = right - frames[frame(9.2)].center
        let plateau = frames[frame(1.8)...frame(3.6)]
        let scale = plateau.map(\.width).min()! / frames[0].width
        let clickFrames = frames[..<frame(held.start)]
        let peak = clickFrames.map(\.width).max()! / frames[0].width
        let motion = horizontalMotion(clickFrames)
        print(String(format: "Click burst: clicks %d, cues %d, hold min %.3fx, peak %.3fx, step %.1f px/frame, acceleration %.1f px/frame². No-click pan during %.1f/%.1f px, settled %.1f/%.1f px, dwell drift %.1f px, preview/export mismatch %.1f/%.1f px (center/width)",
                     clicks.count, cues.count, scale, peak, motion.step, motion.acceleration,
                     out, back, center - right, center - left, jitter, centerMismatch, widthMismatch))
        guard cues.count == 1, restored.clickEvents == clicks, let burst = restored.zoomSegments.first,
              burst.end < held.start, peak <= 2.04,
              burst.automaticSource?.clickIDs == clicks.map(\.id), burst.targetX == clicks[0].x,
              burst.automaticSource?.focusPoints?.map(\.x) == clicks.dropFirst().map(\.x), scale >= 1.96 else {
            throw E2EError.assertionFailed("A burst must preserve every click in one continuous editable zoom.")
        }
        // At 960 px / 24 fps adding a second cursor pan on top of the
        // click trajectory pushed this burst to 34 px/frame and 13.5 px/frame².
        guard motion.step < 27, motion.acceleration < 9 else {
            throw E2EError.assertionFailed("Cursor following accelerated an in-flight click pan.")
        }
        guard out > 10, back < -10, center - right > 75, left - center > 75, jitter <= 3 else {
            throw E2EError.assertionFailed("A held zoom must track sustained cursor movement without clicks and ignore tiny tremors.")
        }
    }

    static func measureZoomHandoff(source: URL, spec: SyntheticVideoSpecification, outputDirectory: URL) async throws {
        let fps = spec.frameRate
        var settings = landmarkSettings(spec)
        settings.zoomFollowsCursor = 0
        let clicks = [
            ClickEvent(time: 0.75, x: 0.39, y: 0.5, button: .left),
            ClickEvent(time: 2.45, x: 0.61, y: 0.5, button: .left),
            ClickEvent(time: 2.95, x: 0.42, y: 0.5, button: .left)
        ]
        let cues = TimelineMath.generateZoomSegments(from: clicks, duration: spec.duration, settings: settings)
        guard cues.count == 1, let burst = cues.first else {
            throw E2EError.assertionFailed("Overlapping click intervals must share one editable zoom.")
        }
        // Once saved, older recordings can have very short overlaps even when the
        // new-recording generator would author a longer handoff.
        let outgoing = ZoomSegment(start: 7, end: 9.25, targetX: 0.39, targetY: 0.5,
                                   scale: 2, zoomEaseIn: 0.7, zoomEaseOut: 0.8)
        let incoming = ZoomSegment(start: 9, end: 11.25, targetX: 0.61, targetY: 0.5,
                                   scale: 2, zoomEaseIn: 0.7, zoomEaseOut: 0.8)
        let adjacent = ZoomSegment(start: incoming.end, end: 13.25, targetX: 0.39, targetY: 0.5,
                                   scale: 2, zoomEaseIn: 0.7, zoomEaseOut: 0.8)
        let instant = ZoomSegment(start: 13.75, end: 14, targetX: 0.44, targetY: 0.5,
                                  scale: 2, kind: .manual, isInstant: true)
        let project = RecordingProject(title: "Zoom handoffs", sourceVideoPath: source.path,
                                      duration: spec.duration, sourceWidth: spec.width, sourceHeight: spec.height,
                                      clickEvents: clicks, editCutTimes: [adjacent.start],
                                      zoomSegments: cues + [outgoing, incoming, adjacent, instant],
                                      settings: settings)
        let (frames, centerMismatch, widthMismatch) = try await renderLandmarks(
            project, name: "zoom-handoff", outputDirectory: outputDirectory
        )

        func frame(_ seconds: Double) -> Int { Int((seconds * Double(fps)).rounded()) }
        func samples(_ lower: Double, _ upper: Double) -> ArraySlice<Landmark> {
            frames[frame(lower)...frame(upper)]
        }
        let overview = frames[0].width
        let full = settings.zoomScale * overview
        let plateau = samples(burst.start + settings.zoomEaseIn + 0.1, burst.end - settings.zoomEaseOut - 0.1)
        let savedHandoff = samples(8.4, 10.0)
        let touching = samples(10.4, 12.15)
        func weakestScale(_ samples: ArraySlice<Landmark>) -> Double {
            samples.map(\.width).min()! / overview
        }
        func rampFrames(_ samples: ArraySlice<Landmark>, entering: Bool) throws -> Int {
            let progress = samples.map { ($0.width - overview) / (full - overview) }
            guard let from = progress.firstIndex(where: { entering ? $0 >= 0.1 : $0 <= 0.9 }),
                  let to = progress.firstIndex(where: { entering ? $0 >= 0.9 : $0 <= 0.1 }) else {
                throw E2EError.assertionFailed("Could not find the visible 10–90% zoom transition.")
            }
            return to - from
        }
        let entry = try rampFrames(samples(burst.start - 0.1, burst.start + settings.zoomEaseIn + 0.1), entering: true)
        let exit = try rampFrames(samples(burst.end - settings.zoomEaseOut - 0.1, burst.end + 0.1), entering: false)
        let snap = frame(instant.start)
        let instantGain = frames[snap].width / frames[snap - 1].width
        let savedPan = savedHandoff.first!.center - savedHandoff.last!.center
        let (peakStep, generatedAcceleration) = horizontalMotion(plateau)
        let savedAcceleration = horizontalMotion(savedHandoff).acceleration
        let turnaround = plateau.map(\.center).min()!
        print(String(format: "Zoom handoffs at %d fps: click plateau %.3fx, saved overlap %.3fx, edit cut %.3fx, pan %.1f px, peak click step %.1f px/frame, peak horizontal acceleration %.1f/%.1f px/frame² (clicks/saved), 10–90%% in/out %d/%d frames, instant %.3fx, preview/export mismatch %.1f/%.1f px (center/width)",
                     fps, weakestScale(plateau), weakestScale(savedHandoff), weakestScale(touching), savedPan, peakStep, generatedAcceleration,
                     savedAcceleration, entry, exit, instantGain, centerMismatch, widthMismatch))
        guard weakestScale(plateau) >= 1.96, weakestScale(savedHandoff) >= 1.96, savedPan > 250 else {
            throw E2EError.assertionFailed("Equal-scale click handoffs must stay magnified while moving to the next target.")
        }
        let reverses = zip(savedHandoff, savedHandoff.dropFirst()).contains { $1.center > $0.center + 2 }
        guard !reverses, savedAcceleration < 15 else {
            throw E2EError.assertionFailed("The old cue ending interrupted the pan to its successor.")
        }
        // At 960 px / 24 fps the old camera jumped 38 px per frame between
        // clicks and spent only 9 / 10 frames on the middle 80% of its ramps.
        guard peakStep < 33, generatedAcceleration < 15, entry >= 11, exit >= 12 else {
            throw E2EError.assertionFailed("The default camera rushes the zoom or the interrupted pan.")
        }
        guard plateau.first!.center - turnaround > 150, plateau.last!.center - turnaround > 100 else {
            throw E2EError.assertionFailed("The interrupted pan must visit the middle target and turn back to the last one.")
        }
        guard instantGain >= 1.95, abs(frames[frame(instant.end) + 1].width - overview) <= 3 else {
            throw E2EError.assertionFailed("Smoothing changed the entry or exit of an explicit instant cut.")
        }
        let cut = frames[frame(adjacent.start)]
        let newPage = frames[frame(13.5)]
        guard abs(newPage.center - frames[0].center) > 40,
              abs(newPage.center - cut.center) <= 2, abs(newPage.width - cut.width) <= 3 else {
            throw E2EError.assertionFailed("The first frame after an edit cut inherited the previous page's zoom.")
        }
    }
}
