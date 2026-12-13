import Foundation

public enum TimelineMath {
    /// Whether captured input can create a zoom inside the visible crop.
    /// Cursor motion alone and clicks on cropped-out browser chrome cannot.
    public static func hasAutomaticZoomInput(in project: RecordingProject) -> Bool {
        let crop = project.settings.sourceCropInsets ?? SourceCropInsets()
        func eligible(_ time: Double, _ x: Double, _ y: Double) -> Bool {
            project.duration.isFinite && project.duration > 0 && time.isFinite && x.isFinite && y.isFinite
                && time >= 0 && time <= project.duration && crop.croppedPoint(x: x, y: y) != nil
        }
        return project.resolvedClickEvents.contains { eligible($0.time, $0.x, $0.y) }
            || (project.settings.resolvedTypingZoom.enabled
                && project.resolvedTypingActivity.contains { eligible($0.time, $0.x, $0.y) })
    }

    public static func generateZoomSegments(
        from clicks: [ClickEvent],
        duration: Double,
        settings: ProjectSettings,
        typingActivity: [TypingActivity] = [],
        discontinuities: [Double] = [],
        separateClicks: Set<UUID> = []
    ) -> [ZoomSegment] {
        guard settings.autoZoomEnabled, duration.isFinite, duration > 0 else { return [] }
        let crop = settings.sourceCropInsets ?? SourceCropInsets()

        func bounded(_ value: Double, fallback: Double) -> Double {
            min(duration, max(0, value.isFinite ? value : fallback))
        }
        let leadIn = bounded(settings.zoomLeadIn, fallback: 0.1)
        let easeIn = bounded(settings.zoomEaseIn, fallback: ProjectSettings.defaultZoomEaseIn)
        let easeOut = bounded(settings.zoomEaseOut, fallback: ProjectSettings.defaultZoomEaseOut)
        let hold = bounded(settings.zoomHold, fallback: ProjectSettings.defaultZoomHold)
        let scale = settings.zoomScale.isFinite ? max(1, settings.zoomScale) : 1.75
        func distance(_ x: Double, _ y: Double, _ otherX: Double, _ otherY: Double) -> Double {
            guard let a = crop.croppedPoint(x: x, y: y),
                  let b = crop.croppedPoint(x: otherX, y: otherY) else { return .infinity }
            return hypot(a.x - b.x, a.y - b.y)
        }
        let sorted = clicks
            .filter { $0.time.isFinite && $0.x.isFinite && $0.y.isFinite && $0.time >= 0 && $0.time <= duration && crop.croppedPoint(x: $0.x, y: $0.y) != nil }
            .sorted { $0.time < $1.time }
        let cuts = discontinuities.filter { $0.isFinite && $0 > 0 && $0 < duration }.sorted()
        let idleDelay = settings.resolvedTypingZoom.idleDelay
        let activity = (settings.resolvedTypingZoom.enabled ? typingActivity : [])
            .filter { $0.time.isFinite && $0.x.isFinite && $0.y.isFinite && $0.time >= 0 && $0.time <= duration && crop.croppedPoint(x: $0.x, y: $0.y) != nil }
            .sorted { $0.time < $1.time }
        struct Burst {
            var first: TypingActivity
            var lastTime: Double
            var events: [TypingActivity]
        }
        var bursts: [Burst] = []
        var clickIndex = 0
        var nextCut = 0
        for event in activity {
            // A toolbar/other-field click is a new focus intent. If typing then
            // returns to the original field, it needs a NEW cue after that click,
            // not an extension of an older cue hidden behind the newer click.
            var interrupted = false
            while nextCut < cuts.count, cuts[nextCut] <= event.time {
                interrupted = true
                nextCut += 1
            }
            while clickIndex < sorted.count, sorted[clickIndex].time <= event.time {
                let click = sorted[clickIndex]
                if let burst = bursts.last, click.time > burst.lastTime,
                   distance(click.x, click.y, burst.first.x, burst.first.y) > 0.08 {
                    interrupted = true
                }
                clickIndex += 1
            }
            if let index = bursts.indices.last,
               !interrupted,
               event.time - bursts[index].lastTime <= idleDelay,
               distance(event.x, event.y, bursts[index].first.x, bursts[index].first.y) <= 0.08 {
                // Keep the field's initial focus, rather than chasing the mouse
                // (or a caret drifting horizontally as the text gets longer).
                bursts[index].lastTime = event.time
                if bursts[index].events.last != event { bursts[index].events.append(event) }
            } else {
                bursts.append(Burst(first: event, lastTime: event.time, events: [event]))
            }
        }

        struct Intent {
            var time: Double
            var x: Double
            var y: Double
            var end: Double
            var clickIDs: [UUID]
            var typing: [TypingActivity]
        }
        var intents = sorted.map {
            // Hold starts after the camera arrives, including when lead-in is
            // clipped by the beginning of the recording.
            Intent(time: $0.time, x: $0.x, y: $0.y,
                   end: min(duration, max(0, $0.time - leadIn) + easeIn + hold + easeOut),
                   clickIDs: [$0.id], typing: [])
        }
        intents += bursts.map {
            Intent(time: $0.first.time, x: $0.first.x, y: $0.first.y,
                   end: min(duration, $0.lastTime + idleDelay + easeOut), clickIDs: [], typing: $0.events)
        }
        // Keep equal-time capture order stable, with verified typing taking over
        // after a click at that timestamp. No cue target is rewritten by a future
        // click at a different location.
        let ordered = intents.enumerated().sorted {
            $0.element.time == $1.element.time ? $0.offset < $1.offset : $0.element.time < $1.element.time
        }.map(\.element)
        var result: [ZoomSegment] = []
        nextCut = 0
        for var intent in ordered {
            while nextCut < cuts.count, cuts[nextCut] <= intent.time { nextCut += 1 }
            let shotStart = nextCut == 0 ? 0 : cuts[nextCut - 1]
            let start = max(shotStart, intent.time - leadIn)
            if nextCut < cuts.count { intent.end = min(cuts[nextCut], intent.end) }
            guard intent.end > start else { continue }
            let isTyping = !intent.typing.isEmpty
            if let index = result.indices.last, result[index].start >= shotStart {
                let last = result[index].automaticSource?.focusPoints?.last
                let separation = distance(last?.x ?? result[index].targetX, last?.y ?? result[index].targetY, intent.x, intent.y)
                let gap = start - result[index].end
                let nearby = separation <= zoomChainMaximumDistance
                let bridge = nearby && settings.resolvedZoomChainGap > 0 && gap <= settings.resolvedZoomChainGap
                let wasTyping = result[index].automaticSource?.typingActivity?.isEmpty == false
                let sameField = gap < 0 && (isTyping ? separation <= 0.12 :
                    wasTyping && separation <= 0.08 && intent.time <= result[index].end - easeOut)
                let clickRun = !isTyping && !wasTyping && (gap < 0 || bridge)
                    && separateClicks.isDisjoint(with: intent.clickIDs)
                if clickRun || sameField {
                    // Keep a single lens envelope. Repeated clicks extend the hold,
                    // but only a change of control contributes a new pan target.
                    if clickRun && separation > 0.04 {
                        let point = ZoomFocusPoint(offset: start - result[index].start, x: intent.x, y: intent.y)
                        result[index].automaticSource?.appendFocus(point)
                    }
                    result[index].automaticSource?.clickIDs?.append(contentsOf: intent.clickIDs)
                    result[index].automaticSource?.typingActivity?.append(contentsOf: intent.typing)
                    let end = max(result[index].end, intent.end)
                    result[index].end = end
                    result[index].automaticSource?.originalEnd = end
                    continue
                }
                // Typing and explicitly styled cues retain independent timing.
                if gap < 0 || (!isTyping && bridge) {
                    let handoff = min(intent.end, start + easeIn + easeOut)
                    let end = isTyping || bridge ? handoff : min(result[index].end, handoff)
                    result[index].end = end
                    result[index].automaticSource?.originalEnd = end
                }
            }
            var segment = ZoomSegment(
                start: start, end: intent.end,
                targetX: intent.x, targetY: intent.y, scale: scale,
                automaticSource: ZoomAutomaticSource(
                    start: start, targetX: intent.x, targetY: intent.y, eventTime: intent.time,
                    clickIDs: intent.clickIDs, typingActivity: intent.typing, originalEnd: intent.end
                )
            )
            if !isTyping, intent.end + 1e-9 < start + easeIn + hold + easeOut {
                segment = ZoomTiming.paced(segment, easeIn: easeIn, hold: hold, easeOut: easeOut, endLimit: intent.end)
            }
            result.append(segment)
        }
        return result
    }

    /// Camera moves between nearby clicks read as one deliberate pan. Distant
    /// targets still zoom out first so the pan never races across the frame.
    public static let zoomChainMaximumDistance = 0.5
    /// Extra seconds a hand-off pan may take beyond the ease-in, and how much
    /// of that is added per normalized unit of distance between the regions.
    public static let handoffPanExtension = 0.25
    public static let handoffPanSecondsPerUnit = 0.6

    /// Global auto-zoom controls rebuild metadata-derived cues while preserving
    /// every explicitly authored manual block (including its ID and timing).
    public static func regenerateAutomaticZoomSegments(in project: inout RecordingProject) {
        let manual = project.zoomSegments.filter { $0.kind == .manual }
        let previousAutomatic = project.zoomSegments.filter { $0.kind == .automatic }
        let sources = manual.compactMap(\.automaticSource)
        let authoredClicks = Set(sources.flatMap { $0.clickIDs ?? [] })
        let authoredTyping = Set(sources.flatMap { $0.typingActivity ?? [] })
        let legacySources = sources.filter { $0.clickIDs == nil && $0.typingActivity == nil }
        func isLegacyMember(time: Double, x: Double, y: Double) -> Bool {
            legacySources.contains { source in
                guard let end = source.originalEnd,
                      source.start.isFinite, end.isFinite, end >= source.start,
                      source.targetX.isFinite, source.targetY.isFinite else { return false }
                return time >= source.start && time <= end
                    && hypot(x - source.targetX, y - source.targetY) <= 0.12
            }
        }
        // Remove taken-over metadata BEFORE grouping it. Filtering only the
        // resulting first anchor lets split bursts (or merged nearby clicks)
        // reappear under a manually shortened/moved block.
        let trace = project.interactionTrace?.resolved(duration: project.duration)
        let remainingClicks = (trace?.clickEvents ?? project.clickEvents).filter {
            !authoredClicks.contains($0.id) && !isLegacyMember(time: $0.time, x: $0.x, y: $0.y)
        }
        let remainingTyping = project.resolvedTypingActivity.filter {
            !authoredTyping.contains($0) && !isLegacyMember(time: $0.time, x: $0.x, y: $0.y)
        }
        // Legacy blocks can carry different user choices even inside one burst.
        // Keep both boundaries of a customized run when rebuilding automatic cues.
        var separateClicks = Set<UUID>()
        var previousStyled = false
        for cue in previousAutomatic.sorted(by: { $0.start < $1.start }) {
            let styled = !cue.isEnabled || cue.isInstant || cue.zoomFollowSpeed != nil
                || cue.motionPreset != .classic || cue.scale != project.settings.zoomScale
                || abs((cue.zoomEaseIn ?? project.settings.zoomEaseIn) - project.settings.zoomEaseIn) > 1e-9
                || abs((cue.zoomEaseOut ?? project.settings.zoomEaseOut) - project.settings.zoomEaseOut) > 1e-9
            if styled || previousStyled, let first = cue.automaticSource?.clickIDs?.first {
                separateClicks.insert(first)
            }
            previousStyled = styled
        }
        let automatic = generateZoomSegments(
            from: remainingClicks,
            duration: project.duration,
            settings: project.settings,
            typingActivity: remainingTyping,
            discontinuities: (project.editCutTimes ?? []) + (trace?.discontinuityTimes ?? []),
            separateClicks: separateClicks
        ).filter { generated in
            !manual.contains { authored in
                guard let source = authored.automaticSource,
                      source.clickIDs == nil, source.typingActivity == nil else { return false }
                if let eventTime = source.eventTime,
                   let generatedSource = generated.automaticSource,
                   let generatedTime = generatedSource.eventTime {
                    return abs(eventTime - generatedTime) < 0.000_1
                        && abs(source.targetX - generatedSource.targetX) < 0.000_1
                        && abs(source.targetY - generatedSource.targetY) < 0.000_1
                }
                // An older saved automatic block has no captured-event anchor.
                return abs(source.start - generated.start) < 0.000_1
                    && abs(source.targetX - generated.targetX) < 0.000_1
                    && abs(source.targetY - generated.targetY) < 0.000_1
            }
        }.map { generated -> ZoomSegment in
            // Keep selection and per-block styling stable while a global timing
            // slider changes the cue's end time. A newly split/added cue receives
            // a fresh identity; manual blocks are preserved verbatim below.
            guard let previous = previousAutomatic.first(where: {
                if let existingSource = $0.automaticSource, let generatedSource = generated.automaticSource,
                   let existingTime = existingSource.eventTime, let generatedTime = generatedSource.eventTime {
                    return abs(existingTime - generatedTime) < 0.000_1
                        && abs(existingSource.targetX - generatedSource.targetX) < 0.000_1
                        && abs(existingSource.targetY - generatedSource.targetY) < 0.000_1
                }
                return abs($0.start - generated.start) < 0.000_1
                    && abs($0.targetX - generated.targetX) < 0.000_1
                    && abs($0.targetY - generated.targetY) < 0.000_1
            }) else { return generated }
            var updated = generated
            updated.id = previous.id
            updated.scale = previous.scale
            updated.isEnabled = previous.isEnabled
            updated.isInstant = previous.isInstant
            updated.zoomEaseIn = previous.zoomEaseIn
            updated.zoomEaseOut = previous.zoomEaseOut
            updated.zoomFollowSpeed = previous.zoomFollowSpeed
            updated.motionPreset = previous.motionPreset
            return updated
        }
        project.zoomSegments = (manual + automatic).sorted { $0.start < $1.start }
    }

    public static func zoomState(
        at time: Double,
        segments: [ZoomSegment],
        settings: ProjectSettings,
        discontinuities: [Double] = []
    ) -> ZoomState {
        ZoomCameraPath(segments: segments, settings: settings, discontinuities: discontinuities)
            .evaluate(at: time).state
    }

    static func motionOffset(
        for segment: ZoomSegment,
        at time: Double,
        settings: ProjectSettings
    ) -> (rotation: Double, x: Double, y: Double) {
        guard segment.motionPreset != .classic, !segment.isInstant else { return (0, 0, 0) }
        let timing = ZoomTiming.resolve(segment, settings: settings)
        let enter = timing.easeIn > 0
            ? ((time - timing.start) / timing.easeIn).clamped(to: 0...1)
            : 1
        // A raised sine is at rest at both ends, so a preset never causes an
        // abrupt pose change when it enters the timeline or finishes settling.
        let entranceSine = sin(.pi * enter)
        let entrance = entranceSine * entranceSine
        let direction = segment.targetX >= 0.5 ? 1.0 : -1.0
        switch segment.motionPreset {
        case .classic:
            return (0, 0, 0)
        case .tiltReveal:
            // About three degrees, with a small diagonal travel, then level
            // before the viewer needs to read the focused interface.
            return (direction * 0.052 * entrance,
                    direction * 0.016 * entrance,
                    -direction * 0.012 * entrance)
        case .slideFocus:
            return (0,
                    direction * 0.050 * entrance,
                    (segment.targetY >= 0.5 ? 1 : -1) * 0.010 * entrance)
        case .softDrift:
            let holdStart = timing.start + timing.easeIn
            let holdEnd = timing.end - timing.easeOut
            guard holdEnd > holdStart else { return (0, 0, 0) }
            let hold = ((time - holdStart) / (holdEnd - holdStart)).clamped(to: 0...1)
            let driftSine = sin(.pi * hold)
            let drift = driftSine * driftSine
            return (0, direction * 0.012 * drift, -0.007 * drift)
        }
    }

    /// A navigation or capture-geometry change also ends a shot, even in an
    /// unedited recording. Resolve the trace once per global timing change.
    private static func zoomCuts(in project: RecordingProject, trace: InteractionTraceResolution?) -> [Double] {
        ((project.editCutTimes ?? []) + (trace?.discontinuityTimes ?? []))
            .filter { $0.isFinite && $0 > 0 && $0 < project.duration }.sorted()
    }

    public static func zoomTimingLimit(for segment: ZoomSegment, in project: RecordingProject) -> Double {
        // A continuous capture with one geometry has no trace cuts. Avoid
        // sorting and materializing its entire cursor path on every slider tick.
        // For potential cuts, retain the resolver's validation and ID semantics.
        let trace = project.interactionTrace.flatMap { trace -> InteractionTraceResolution? in
            guard let first = trace.events.first, trace.events.contains(where: {
                $0.kind == .discontinuity || $0.geometryGeneration != first.geometryGeneration
            }) else { return nil }
            return trace.resolved(duration: project.duration)
        }
        return zoomTimingLimit(after: segment.start, cuts: zoomCuts(in: project, trace: trace), duration: project.duration)
    }

    private static func zoomTimingLimit(after start: Double, cuts: [Double], duration: Double) -> Double {
        var low = 0, high = cuts.count
        while low < high {
            let mid = low + (high - low) / 2
            if cuts[mid] <= start + 0.000_001 { low = mid + 1 } else { high = mid }
        }
        return low < cuts.count ? cuts[low] : duration
    }

    /// Explicit global timing edits shared by the Inspector and MCP. Existing
    /// projects are never migrated on load. Manual blocks keep their geometry
    /// and effective timings even if they previously inherited project speeds.
    public static func setAutomaticZoomTiming(
        in project: inout RecordingProject,
        easeIn: Double? = nil,
        hold: Double? = nil,
        easeOut: Double? = nil
    ) {
        guard project.duration.isFinite, project.duration > 0,
              easeIn?.isFinite != false, hold?.isFinite != false, easeOut?.isFinite != false,
              easeIn != nil || hold != nil || easeOut != nil else { return }
        let oldSettings = project.settings
        let original = project.zoomSegments
        let trace = project.interactionTrace?.resolved(duration: project.duration)
        let cuts = zoomCuts(in: project, trace: trace)
        let limits = original.map { zoomTimingLimit(after: $0.start, cuts: cuts, duration: project.duration) }
        let order = original.indices.filter { original[$0].kind == .automatic && original[$0].isEnabled }
            .sorted { original[$0].start < original[$1].start }
        let handedOff = Set(zip(order, order.dropFirst()).compactMap { index, nextIndex -> Int? in
            original[nextIndex].start < original[index].end
                && original[nextIndex].start < limits[index] ? index : nil
        })
        if let easeIn { project.settings.zoomEaseIn = max(0, easeIn) }
        if let hold { project.settings.zoomHold = max(0, hold) }
        if let easeOut { project.settings.zoomEaseOut = max(0, easeOut) }
        let typing = project.settings.resolvedTypingZoom.enabled ? project.resolvedTypingActivity : []
        var clickTimes: [UUID: Double] = [:]
        if hold != nil {
            for click in trace?.clickEvents ?? project.clickEvents { clickTimes[click.id] = click.time }
        }
        for index in project.zoomSegments.indices {
            let segment = original[index]
            let timing = ZoomTiming.resolve(segment, settings: oldSettings)
            if segment.kind == .manual {
                if easeIn != nil, segment.zoomEaseIn == nil, !segment.isInstant {
                    project.zoomSegments[index].zoomEaseIn = oldSettings.zoomEaseIn.isFinite
                        ? max(0, oldSettings.zoomEaseIn) : ProjectSettings.defaultZoomEaseIn
                }
                if easeOut != nil, segment.zoomEaseOut == nil, !segment.isInstant {
                    project.zoomSegments[index].zoomEaseOut = oldSettings.zoomEaseOut.isFinite
                        ? max(0, oldSettings.zoomEaseOut) : ProjectSettings.defaultZoomEaseOut
                }
                continue
            }
            guard !segment.isInstant else { continue }
            let isTyping = segment.automaticSource?.typingActivity?.isEmpty == false || typing.contains {
                $0.time >= segment.start && $0.time <= segment.end
                    && hypot($0.x - segment.targetX, $0.y - segment.targetY) <= 0.12
            }
            var timingSource = segment
            if handedOff.contains(index) {
                // A successor may have truncated this cue before its declared
                // transitions fit. Keep their original intent while retiming;
                // repeatedly editing one speed must not compress the other.
                let incoming = segment.zoomEaseIn ?? oldSettings.zoomEaseIn
                let outgoing = segment.zoomEaseOut ?? oldSettings.zoomEaseOut
                if incoming.isFinite, outgoing.isFinite {
                    timingSource.end = segment.start + max(0, incoming) + timing.hold + max(0, outgoing)
                }
            }
            // The project hold starts after the last action in a grouped shot.
            var span = segment.automaticSource?.focusPoints?.last?.offset ?? 0
            if let ids = segment.automaticSource?.clickIDs, ids.count > 1,
               let last = ids.last, let time = clickTimes[last] {
                span = max(span, time - oldSettings.zoomLeadIn - segment.start)
            }
            project.zoomSegments[index] = ZoomTiming.retimed(
                timingSource,
                easeIn: easeIn,
                hold: isTyping ? nil : hold.map { span + max(0, $0) },
                easeOut: easeOut,
                settings: oldSettings,
                endLimit: limits[index]
            )
        }
        // Work backwards so an earlier focus cannot reappear after its successor.
        for pair in zip(order, order.dropFirst()).reversed() {
            let (index, nextIndex) = pair
            guard !original[index].isInstant else { continue }
            let old = ZoomTiming.resolve(original[index], settings: oldSettings)
            let oldNext = ZoomTiming.resolve(original[nextIndex], settings: oldSettings)
            var segment = project.zoomSegments[index]
            let timing = ZoomTiming.resolve(segment, settings: project.settings)
            let next = ZoomTiming.resolve(project.zoomSegments[nextIndex], settings: project.settings)
            let handoff = min(limits[index], next.end, next.fullZoomStart + timing.easeOut)
            if old.zoomOutStart >= oldNext.fullZoomStart - 0.000_001 {
                // Preserve an already committed nearby-click handoff.
                segment.end = max(segment.end, handoff)
            }
            if segment.end > handoff, handoff > segment.start {
                // A new focus ends the readable hold. Keep the declared speeds
                // so another identical API request does not refit them again.
                segment.end = handoff
            }
            project.zoomSegments[index] = segment
        }
        for index in project.zoomSegments.indices where project.zoomSegments[index].kind == .automatic {
            let end = project.zoomSegments[index].end
            project.zoomSegments[index].automaticSource?.originalEnd = end
        }
        mergeRetimedClicks(in: &project, cuts: cuts)
    }

    /// Timing edits can join previously separate shots. Combine only existing
    /// click blocks, so deleted actions and manually edited intervals stay put.
    private static func mergeRetimedClicks(in project: inout RecordingProject, cuts: [Double]) {
        func isClick(_ cue: ZoomSegment) -> Bool {
            cue.kind == .automatic && cue.isEnabled && !cue.isInstant
                && cue.automaticSource?.clickIDs?.isEmpty == false
                && cue.automaticSource?.typingActivity?.isEmpty != false
        }
        var merged: [ZoomSegment] = []
        for cue in project.zoomSegments {
            guard let i = merged.indices.last, isClick(cue), isClick(merged[i]),
                  cue.start >= merged[i].start, cue.start < merged[i].end,
                  cue.scale == merged[i].scale, cue.motionPreset == merged[i].motionPreset,
                  cue.zoomFollowSpeed == merged[i].zoomFollowSpeed,
                  cue.start < zoomTimingLimit(after: merged[i].start, cuts: cuts, duration: project.duration) else {
                merged.append(cue)
                continue
            }
            let offset = cue.start - merged[i].start
            let last = merged[i].automaticSource?.focusPoints?.last
            if hypot(cue.targetX - (last?.x ?? merged[i].targetX), cue.targetY - (last?.y ?? merged[i].targetY)) > 0.04 {
                merged[i].automaticSource?.appendFocus(.init(offset: offset, x: cue.targetX, y: cue.targetY))
            }
            for var point in cue.automaticSource?.focusPoints ?? [] {
                point.offset += offset
                merged[i].automaticSource?.appendFocus(point)
            }
            merged[i].automaticSource?.clickIDs?.append(contentsOf: cue.automaticSource?.clickIDs ?? [])
            merged[i].end = cue.end
            merged[i].zoomEaseOut = cue.zoomEaseOut
            merged[i].automaticSource?.originalEnd = cue.end
        }
        project.zoomSegments = merged
    }

    public static func applyRelaxedZoomPacing(in project: inout RecordingProject) {
        setAutomaticZoomTiming(in: &project, easeIn: ProjectSettings.defaultZoomEaseIn,
                               hold: ProjectSettings.defaultZoomHold, easeOut: ProjectSettings.defaultZoomEaseOut)
    }

    /// Retimes existing automatic zooms when the global Hold control changes.
    /// Manual timeline blocks retain their explicitly edited duration.
    public static func adjustAutomaticHold(
        in segments: inout [ZoomSegment],
        by delta: Double,
        duration: Double
    ) {
        guard delta.isFinite, duration.isFinite, duration >= 0 else { return }
        for index in segments.indices where segments[index].kind == .automatic {
            let minimumEnd = min(duration, segments[index].start + 0.01)
            segments[index].end = min(
                duration,
                max(minimumEnd, segments[index].end + delta)
            )
        }
    }

    /// Ordinary click-hold changes must not shorten a keyboard-focused hold or
    /// reset a user's retimed blocks. Typing has its own explicit idle control.
    public static func adjustAutomaticClickHold(in project: inout RecordingProject, by delta: Double) {
        guard delta.isFinite else { return }
        let typing = project.settings.resolvedTypingZoom.enabled ? project.resolvedTypingActivity : []
        for index in project.zoomSegments.indices where project.zoomSegments[index].kind == .automatic {
            let segment = project.zoomSegments[index]
            let containsTyping = typing.contains {
                $0.time >= segment.start && $0.time <= segment.end
                    && hypot($0.x - segment.targetX, $0.y - segment.targetY) <= 0.12
            }
            guard !containsTyping else { continue }
            project.zoomSegments[index].end = min(
                project.duration,
                max(min(project.duration, segment.start + 0.01), segment.end + delta)
            )
        }
    }

    public static func cursorPosition(at time: Double, samples: [CursorSample], interpolate: Bool = true) -> CursorSample? {
        guard let first = samples.first else { return nil }
        if time <= first.time { return first }
        guard let last = samples.last else { return first }
        if time >= last.time { return last }

        var low = 0
        var high = samples.count - 1
        while low + 1 < high {
            let middle = (low + high) / 2
            if samples[middle].time <= time {
                low = middle
            } else {
                high = middle
            }
        }

        let lhs = samples[low]
        guard interpolate else { return lhs }
        let rhs = samples[high]
        let span = max(0.000_001, rhs.time - lhs.time)
        let raw = ((time - lhs.time) / span).clamped(to: 0...1)

        // A smooth-step on every individual sample interval stops the cursor at
        // every sample and creates visible micro-stutter at 60/120 Hz. Cubic
        // Hermite interpolation uses the neighbouring samples to maintain
        // velocity through interval boundaries. Per-axis monotone tangents keep
        // sharp turns from overshooting the recorded bounding box.
        let previous = low > 0 ? samples[low - 1] : nil
        let next = high + 1 < samples.count ? samples[high + 1] : nil
        return CursorSample(
            time: time,
            x: monotoneCursorCoordinate(
                at: raw,
                lhs: lhs.x,
                rhs: rhs.x,
                previous: previous.map { ($0.x, $0.time) },
                next: next.map { ($0.x, $0.time) },
                lhsTime: lhs.time,
                rhsTime: rhs.time
            ).clamped(to: 0...1),
            y: monotoneCursorCoordinate(
                at: raw,
                lhs: lhs.y,
                rhs: rhs.y,
                previous: previous.map { ($0.y, $0.time) },
                next: next.map { ($0.y, $0.time) },
                lhsTime: lhs.time,
                rhsTime: rhs.time
            ).clamped(to: 0...1),
            // Cursor shape is discrete metadata. Hold the last observed shape
            // until the next sample instead of visually switching mid-flight.
            cursorKind: raw >= 1 ? rhs.cursorKind : lhs.cursorKind,
            isDragging: raw >= 1 ? rhs.isDragging : lhs.isDragging
        )
    }

    private static func monotoneCursorCoordinate(
        at progress: Double,
        lhs: Double,
        rhs: Double,
        previous: (value: Double, time: Double)?,
        next: (value: Double, time: Double)?,
        lhsTime: Double,
        rhsTime: Double
    ) -> Double {
        let span = max(0.000_001, rhsTime - lhsTime)
        let currentSlope = (rhs - lhs) / span
        let incomingSlope: Double
        if let previous {
            incomingSlope = (lhs - previous.value) / max(0.000_001, lhsTime - previous.time)
        } else {
            incomingSlope = currentSlope
        }
        let outgoingSlope: Double
        if let next {
            outgoingSlope = (next.value - rhs) / max(0.000_001, next.time - rhsTime)
        } else {
            outgoingSlope = currentSlope
        }

        let lhsTangent = monotoneTangent(incomingSlope, currentSlope)
        let rhsTangent = monotoneTangent(currentSlope, outgoingSlope)
        let t = progress.clamped(to: 0...1)
        let t2 = t * t
        let t3 = t2 * t
        let h00 = 2 * t3 - 3 * t2 + 1
        let h10 = t3 - 2 * t2 + t
        let h01 = -2 * t3 + 3 * t2
        let h11 = t3 - t2
        let value = h00 * lhs
            + h10 * span * lhsTangent
            + h01 * rhs
            + h11 * span * rhsTangent
        return value.clamped(to: min(lhs, rhs)...max(lhs, rhs))
    }

    private static func monotoneTangent(_ lhs: Double, _ rhs: Double) -> Double {
        guard lhs.isFinite, rhs.isFinite, lhs * rhs > 0 else { return 0 }
        let average = (lhs + rhs) / 2
        let limit = 3 * min(abs(lhs), abs(rhs))
        return average.sign == .minus ? -min(abs(average), limit) : min(average, limit)
    }

    public static func smoothStep(_ value: Double) -> Double {
        let t = value.clamped(to: 0...1)
        return t * t * (3 - 2 * t)
    }

    public static func smootherStep(_ value: Double) -> Double {
        let t = value.clamped(to: 0...1)
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    /// Integrate a smooth acceleration and deceleration around a short constant-speed
    /// middle. The area under the velocity curve is one, so distance and timing stay
    /// exact even when a short shot compresses the move.
    public static func cinematicEase(_ value: Double) -> Double {
        let t = value.clamped(to: 0...1)
        let acceleration = 0.34
        let deceleration = 0.41
        let cruiseSpeed = 1 / (1 - (acceleration + deceleration) / 2)

        func rampDistance(_ elapsed: Double, duration: Double) -> Double {
            let u = elapsed / duration
            return cruiseSpeed * duration * u * u * u * (1 - 0.5 * u)
        }
        if t < acceleration { return rampDistance(t, duration: acceleration) }
        if t > 1 - deceleration { return 1 - rampDistance(1 - t, duration: deceleration) }
        return cruiseSpeed * (t - acceleration / 2)
    }

    /// Envelope of a single cue at a normalized time, exposed for tests and
    /// for UI curve previews. `value` is the fraction of the transition that
    /// has elapsed when entering, or the fraction remaining when leaving.
    public static func transitionAmount(
        _ value: Double,
        style: ScreenAnimationStyle,
        isEntering: Bool
    ) -> Double {
        zoomCurve(value, style: style, isEntering: isEntering)
    }

    private static func zoomCurve(
        _ value: Double,
        style: ScreenAnimationStyle,
        isEntering: Bool
    ) -> Double {
        let t = value.clamped(to: 0...1)
        switch style {
        case .cinematic:
            // The exit value counts down. Mirror it so both directions share the same velocity profile.
            return isEntering ? cinematicEase(t) : 1 - cinematicEase(1 - t)
        case .focused:
            // Responsive on the way in, calm on the way back to the overview.
            return isEntering ? 1 - pow(1 - t, 3) : smootherStep(t)
        case .smooth:
            // Zero velocity and acceleration at both ends prevents visible jolts.
            return smootherStep(t)
        case .gentle:
            return (1 - cos(.pi * t)) / 2
        case .snappy:
            return isEntering ? 1 - pow(1 - t, 5) : smoothStep(t)
        }
    }

    static func clampedFocus(_ value: Double, scale: Double) -> Double {
        guard scale > 1 else { return 0.5 }
        let halfVisible = 0.5 / scale
        return value.clamped(to: halfVisible...(1 - halfVisible))
    }
}

public extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

private extension ZoomAutomaticSource {
    mutating func appendFocus(_ point: ZoomFocusPoint) {
        if focusPoints == nil { focusPoints = [] }
        focusPoints?.append(point)
    }
}
