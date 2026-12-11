import FocusStudioCore
import Foundation

// Read-only tools shared by external clients and the in-app assistant.
// Explicit reads can inspect a closed project and verify current recorder
// state without switching the editor or depending on a prior prompt summary.

// MARK: - get_project

/// A library project in full, read without opening it in the editor.
public struct GetProjectTool: AIAssistantTool {
    public let name = "get_project"
    public let summary = "Describe one project without opening it: look, audio, source size, up to 70 zooms and 50 chapters, sampled clicks/typing, and region_effects with stable IDs, source-normalized rectangles and source/output ranges (null output range means trimmed away). Includes available presets and total counts. Times are seconds; coordinates start at top-left."

    public init() {}

    public var parametersSchema: [String: Any] {
        [
            "type": "object",
            "properties": [
                "project_id": ["type": "string", "description": "A project id from list_projects."],
            ],
        ]
    }

    public func run(
        arguments raw: [String: Any],
        context: AIAssistantContext,
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> AIToolResult {
        let app = try AIToolSupport.requireApp(context)
        let requested = try await Self.projectID(AIToolArguments(raw), context: context, app: app)
        let (found, openID, tracks, library, selectedZoomID) = await MainActor.run {
            (app.project(id: requested), app.openProjectID, app.bundledMusicTracks, app.libraryDirectory, app.selectedEditorZoomID)
        }
        guard let project = found else {
            throw AIToolError.invalidArgument("No project has the id \(requested.uuidString). Call list_projects for the current ids.")
        }
        let isOpen = openID == project.id
        let assets = AIProjectReport.assetsDirectory(for: project, libraryRoot: context.projectsDirectory ?? library)
        let title = AIProjectSummary(project: project).displayTitle
        var lines = ["Project \"\(title)\" (id \(project.id.uuidString), \(isOpen ? "open in the editor" : "not open in the editor"))"]
        // The structured response already lists the cues. Avoid repeating long
        // cue lists in prose so projects retain the full structured row budget.
        lines.append(AIProjectReport.summary(of: project, assetsDirectory: assets ?? context.assetsDirectory,
                                             includeZoomDetails: project.zoomSegments.count <= AIProjectReport.maximumListedZooms))
        let data = AIProjectReport.data(of: project, isOpen: isOpen, assetsDirectory: assets, musicTracks: tracks,
                                        selectedZoomID: selectedZoomID)
        if let id = data["selected_zoom_id"]?.stringValue { lines.append("Selected zoom: \(id)") }
        lines.append("Structured detail includes the selected zoom, the first 70 zooms, and up to 200 sampled clicks and typing moments each.")
        return AIToolResult(text: lines.joined(separator: "\n"), data: data)
    }

    /// The `project_id` argument, else the project the call is pinned to,
    /// else the project open in the editor.
    static func projectID(_ arguments: AIToolArguments, context: AIAssistantContext, app: any AppControlling) async throws -> UUID {
        if let raw = arguments.string("project_id") {
            guard let id = UUID(uuidString: raw) else {
                throw AIToolError.invalidArgument("\"project_id\" must be a project id from list_projects (got \"\(raw)\").")
            }
            return id
        }
        if let pinned = context.projectID { return pinned }
        if let open = await app.openProjectID { return open }
        throw AIToolError.invalidArgument("Missing required argument \"project_id\" (a project id from list_projects).")
    }
}

// MARK: - get_status

/// What the app is doing and what it may do: version, recording state, the
/// open project, the library size, permissions and the bundled music.
public struct GetStatusTool: AIAssistantTool {
    public let name = "get_status"
    public let summary = "Report Focus Studio's state: version, whether it is counting down or recording (for how long, whether it is paused, and when it stops by itself), which project is open in the editor, how many projects the library has, which permissions are granted (Screen Recording, Accessibility, Input Monitoring) and the bundled music tracks and background image IDs."

    public init() {}

    public var parametersSchema: [String: Any] {
        ["type": "object", "properties": [String: Any]()]
    }

    public func run(
        arguments raw: [String: Any],
        context: AIAssistantContext,
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> AIToolResult {
        let app = try AIToolSupport.requireApp(context)
        let (phase, elapsed, remaining, paused, openID, projectCount, permissions, tracks, control) = await MainActor.run {
            let permissions = app.permissionStatus
            let control = context.isExternal ? app.externalControlStatus(permissions: permissions, connectionID: context.recordingControlConnectionID) : nil
            return (app.recordingPhase, app.recordingElapsed, app.recordingRemaining, app.recordingPhase == .recording && app.isRecordingPaused,
                    app.openProjectID, app.projectSummaries.count, permissions, app.bundledMusicTracks, control)
        }
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String

        var lines = ["Focus Studio \(version ?? "(version unknown)")\(build.map { " (build \($0))" } ?? "")"]
        var recording = "Recording: \(phase.label)"
        if phase == .recording, let elapsed { recording += " for \(AIToolSupport.seconds(elapsed)) s" }
        if paused {
            recording += ", paused (paused time is not recorded"
            if let remaining { recording += "; \(AIToolSupport.seconds(remaining)) s of recording remain after resume" }
            recording += ")"
        } else if phase == .recording, let remaining {
            recording += " (it stops by itself in \(AIToolSupport.seconds(remaining)) s)"
        }
        lines.append(recording)
        lines.append(openID.map { "Editor: project \($0.uuidString) is open" } ?? "Editor: closed")
        if let blocker = control?["edit_blocker"]?["message"]?.stringValue { lines.append(blocker) }
        lines.append("Library: \(projectCount) projects")
        func granted(_ value: Bool) -> String { value ? "granted" : "missing" }
        lines.append("Permissions: Screen Recording \(granted(permissions.screenRecording)), Accessibility \(granted(permissions.accessibility)), Input Monitoring \(granted(permissions.inputMonitoring))")
        if !permissions.screenRecording {
            lines.append("Recording needs Screen Recording permission: System Settings › Privacy & Security › Screen Recording, then relaunch Focus Studio.")
        }
        if !tracks.isEmpty {
            lines.append("Bundled music: " + tracks.map { "\($0.title) (\($0.id))" }.joined(separator: ", "))
        }

        let backgrounds = BackgroundCatalog.bundled?.assets ?? []
        if !backgrounds.isEmpty {
            lines.append("Bundled background IDs: " + backgrounds.map(\.id).joined(separator: ", "))
        }

        var failure = AIJSONValue.null
        if case let .failed(message) = phase { failure = AIJSONValue(message) }
        var data: [String: AIJSONValue] = [
            "app": [
                "name": "Focus Studio",
                "version": version.map { AIJSONValue($0) } ?? .null,
                "build": build.map { AIJSONValue($0) } ?? .null,
                "path": AIJSONValue(Bundle.main.bundlePath),
            ],
            "recording": [
                "state": AIJSONValue(phase.code),
                // Seconds recorded so far; paused time is left out.
                "elapsed": phase == .recording ? elapsed.map { AIJSONValue.rounded($0, places: 1) } ?? .null : .null,
                // Seconds of recording left before a duration stops it; it
                // does not count down while paused.
                "remaining": phase == .recording ? remaining.map { AIJSONValue.rounded($0, places: 1) } ?? .null : .null,
                // A pause from the control bar or the recording's MCP connection.
                "paused": AIJSONValue(paused),
                "error": failure,
            ],
            "open_project_id": openID.map { AIJSONValue($0.uuidString) } ?? .null,
            "library_count": AIJSONValue(projectCount),
            "permissions": [
                "screen_recording": AIJSONValue(permissions.screenRecording),
                "accessibility": AIJSONValue(permissions.accessibility),
                "input_monitoring": AIJSONValue(permissions.inputMonitoring),
            ],
            "background_images": .array(backgrounds.map { ["id": AIJSONValue($0.id), "title": AIJSONValue($0.title)] }),
            "music_tracks": .array(tracks.map { track in
                [
                    "id": AIJSONValue(track.id),
                    "title": AIJSONValue(track.title),
                    "mood": AIJSONValue(track.mood),
                    "duration": .rounded(track.durationSeconds, places: 1),
                    "suggested_volume": .rounded(track.suggestedVolume, places: 2),
                ]
            }),
        ]
        data["control"] = control
        return AIToolResult(text: lines.joined(separator: "\n"), data: .object(data))
    }
}
