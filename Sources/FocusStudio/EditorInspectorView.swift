import AppKit
import FocusStudioAutomation
import FocusStudioCore
import ImageIO
import SwiftUI

enum EditorTool: String, CaseIterable, Identifiable {
    case video
    case zoom
    case focus
    case chapters
    case design
    case cursor
    case audio
    case animation
    case export

    var id: String { rawValue }
    var title: String { self == .focus ? "Local emphasis" : rawValue.capitalized }
    var icon: String {
        switch self {
        case .video: return "film.stack"
        case .zoom: return "plus.magnifyingglass"
        case .focus: return "viewfinder"
        case .chapters: return "bookmark"
        case .design: return "paintpalette"
        case .cursor: return "cursorarrow"
        case .audio: return "waveform"
        case .animation: return "sparkles"
        case .export: return "slider.horizontal.3"
        }
    }
}

// Shared labels keep the inspector, timeline and accessibility descriptions
// consistent without storing localized text in project files.
extension ZoomMotionPreset {
    var displayTitle: String {
        switch self {
        case .classic: return "Classic push-in"
        case .tiltReveal: return "Tilt reveal"
        case .slideFocus: return "Slide to focus"
        case .softDrift: return "Soft drift"
        }
    }

    var displayDescription: String {
        switch self {
        case .classic: return "Push straight toward the detail, then return."
        case .tiltReveal: return "Approach at an angle, then settle back to level."
        case .slideFocus: return "Glide sideways into the detail, then return."
        case .softDrift: return "Float gently around the detail before returning."
        }
    }

    var timelineSymbol: String? {
        switch self {
        case .classic: return nil
        case .tiltReveal: return "rotate.right"
        case .slideFocus: return "arrow.right"
        case .softDrift: return "wind"
        }
    }
}

struct EditorInspectorView: View {
    @EnvironmentObject private var model: StudioModel
    @Environment(\.textCompletion) private var textCompletion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var project: RecordingProject
    @Binding var selectedZoomID: UUID?
    @Binding var selectedChapterID: UUID?
    @Binding var selectedClipID: UUID?
    @Binding var selectedRegionEffectID: UUID?
    @Binding var currentTime: Double
    let playbackClock: EditorPlaybackClock
    let tool: EditorTool
    let isVideoEditing: Bool
    let canUndoVideoEdit: Bool
    let canRedoVideoEdit: Bool
    let onVideoEdit: (DemoVideoEditOperation) -> Void
    let onUndoVideoEdit: () -> Void
    let onRedoVideoEdit: () -> Void
    let onImportMedia: () -> Void
    let onCreateMediaWithAI: () -> Void
    let onInsertMedia: (UUID) -> Void
    let onImportSharedMedia: (UUID) -> Void
    let onSaveMediaToShared: (UUID) -> Void
    let isImportingMedia: Bool
    let onSelectRegion: (UUID?) -> Void
    let onPausePlayback: () -> Void
    @State private var isGeneratingChapters = false
    @State private var chapterError: String?
    @State private var trimStartDraft = 0.0
    @State private var trimEndDraft = 0.0
    @State private var transitionDurationDraft = 0.5
    @State private var transitionOutgoingDraft = 0.25
    @State private var transitionIncomingDraft = 0.25
    @State private var transitionOutgoingCurveDraft: DemoTransitionCurve = .linear
    @State private var transitionIncomingCurveDraft: DemoTransitionCurve = .linear
    @State private var sourceAudioDraft = 1.0
    @State private var imageDurationDraft = 3.0
    @State private var isMediaLibraryExpanded = false
    @State private var isClipSoundExpanded = false
    @State private var isTransitionDetailExpanded = false
    private let systemWallpapers = SystemWallpaperCatalog.installed
    @State private var showsAllBackgrounds = false

    private var selectedZoomIndex: Int? {
        guard let selectedZoomID else { return nil }
        return project.zoomSegments.firstIndex { $0.id == selectedZoomID }
    }

    private var hasMissingInteractionTrace: Bool {
        project.settings.autoZoomEnabled
            && project.zoomSegments.isEmpty
            && !TimelineMath.hasAutomaticZoomInput(in: project)
    }

    private var missingInteractionWarning: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("No automatic zoom cues", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(StudioTheme.warning)
            Text("No clicks or typing were captured inside the visible video. Browser automation may not send system mouse events. For manual recording, check Accessibility and Input Monitoring.")
                .font(.system(size: 10))
                .foregroundStyle(StudioTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Text("Double-click the Zoom lane to add a focus, or let your AI tool add zooms at the times it interacted with the page.")
                .font(.system(size: 10))
                .foregroundStyle(StudioTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .lineSpacing(2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("editor.missingInteractionEvents")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: tool == .zoom ? 12 : 18) {
                HStack {
                    Image(systemName: tool.icon)
                        .foregroundStyle(StudioTheme.purple)
                    Text(LocalizedStringKey(tool.title))
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    if tool == .zoom, let index = selectedZoomIndex {
                        Text(LocalizedStringKey(project.zoomSegments[index].kind == .automatic ? "Automatic cue" : "Manually edited"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(StudioTheme.secondaryText)
                    }
                }

                Divider().overlay(StudioTheme.line)

                switch tool {
                case .video:
                    videoInspector
                case .zoom:
                    if !project.zoomSegments.isEmpty {
                        Picker("Selected zoom", selection: $selectedZoomID) {
                            Text("Select a zoom").tag(Optional<UUID>.none)
                            ForEach(Array(project.zoomSegments.enumerated()), id: \.element.id) { offset, segment in
                                let number = offset + 1
                                Text("Zoom \(number) · \(segment.start, specifier: "%.2f")–\(segment.end, specifier: "%.2f")s")
                                    .tag(Optional(segment.id))
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("editor.selectedZoom")
                    }
                    zoomInspector
                case .focus:
                    EditorRegionEffectInspector(project: $project, selectedID: $selectedRegionEffectID,
                                                currentTime: $currentTime, onSelectRegion: onSelectRegion)
                        .disabled(isVideoEditing)
                case .chapters:
                    chaptersInspector
                case .design:
                    designInspector
                case .cursor:
                    cursorInspector
                case .audio:
                    audioInspector
                case .animation:
                    animationInspector
                case .export:
                    exportInspector
                }
            }
            .padding(18)
            .animation(reduceMotion ? nil : StudioMotion.hover,
                       value: tool == .zoom ? selectedZoomIndex.map { project.zoomSegments[$0].isInstant } : nil)
        }
        .background(StudioTheme.panel)
        .onAppear(perform: syncVideoDrafts)
        .onChange(of: selectedClipID) { _, _ in syncVideoDrafts() }
        .onChange(of: project.videoClips) { _, _ in syncVideoDrafts() }
        .onChange(of: project.videoTransitions) { _, _ in syncVideoDrafts() }
    }

    @ViewBuilder
    private var zoomInspector: some View {
        if let index = selectedZoomIndex {
            let selected = project.zoomSegments[index]
            let zoom = Binding<ZoomSegment>(
                get: { project.zoomSegments.first { $0.id == selected.id } ?? selected },
                set: { updated in
                    guard let liveIndex = project.zoomSegments.firstIndex(where: { $0.id == selected.id }) else { return }
                    let previous = project.zoomSegments[liveIndex]
                    guard updated != previous else { return }
                    var authored = updated
                    if previous.kind == .automatic, updated.kind == .automatic {
                        // Focus, scale, enabled and instant edits are authored
                        // choices too. Preserve their captured-event ownership.
                        let takeover = ZoomTiming.applying(.move(previous.start), to: previous, projectDuration: project.duration, settings: project.settings)
                        authored.kind = .manual
                        authored.automaticSource = takeover.automaticSource
                    }
                    authored.automaticSource?.retainedZoomEntrance = nil
                    // Timing edits may also promote a new initial focus when
                    // trimming. Only the focus sliders replace the pan path.
                    if updated.start == previous.start,
                       updated.targetX != previous.targetX || updated.targetY != previous.targetY {
                        authored.automaticSource?.focusPoints = nil
                    }
                    project.zoomSegments[liveIndex] = authored
                }
            )
            let timing = ZoomTiming.resolve(zoom.wrappedValue, settings: project.settings)
            InspectorSection("Camera move") {
                HStack {
                    Toggle("Enabled", isOn: zoom.isEnabled)
                        .toggleStyle(.switch)
                    Spacer()
                    Toggle("Instant animation", isOn: zoom.isInstant)
                }
                .font(.system(size: 11))
                .controlSize(.small)
                if !selected.isInstant {
                    Picker("Motion preset", selection: zoom.motionPreset) {
                        ForEach(ZoomMotionPreset.allCases, id: \.self) { preset in
                            Text(LocalizedStringKey(preset.displayTitle)).tag(preset)
                        }
                    }
                    .controlSize(.small)
                    .accessibilityIdentifier("editor.zoomMotionPreset")
                    .help(LocalizedStringKey(selected.motionPreset.displayDescription))
                }
                LabeledSlider(value: zoom.scale, range: 1.1...3, label: "Scale", suffix: "×", decimals: 2)
                Divider()
                segmentFollowSpeedControl(selected)
            }
            if !selected.isInstant {
                InspectorSection("Zoom timing") {
                    ZoomTimingGraph(timing: timing, style: project.settings.screenAnimation,
                                    clock: playbackClock, currentTime: $currentTime)
                    HStack(spacing: 5) {
                        ForEach(ZoomPace.allCases, id: \.self) { pace in
                            let active = pace.matches(timing)
                            Button {
                                guard !active else { return }
                                zoom.wrappedValue = pace.apply(to: zoom.wrappedValue, in: project)
                            } label: {
                                Text(LocalizedStringKey(pace.rawValue))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(active ? Color.white : StudioTheme.text)
                                    .frame(maxWidth: .infinity, minHeight: 23)
                                    .background(active ? StudioTheme.purpleTrackEnd : StudioTheme.controlFill,
                                                in: RoundedRectangle(cornerRadius: 6))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(active ? .isSelected : [])
                        }
                        Button {
                            zoom.wrappedValue = ZoomTiming.applying(.resetTransitions, to: zoom.wrappedValue,
                                projectDuration: TimelineMath.zoomTimingLimit(for: zoom.wrappedValue, in: project),
                                settings: project.settings)
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                        }
                        .accessibilityLabel(Text("Use project speeds"))
                        .help("Use project speeds")
                    }
                    .controlSize(.small)
                    NumberField(title: "Zoom in", value: segmentTimingBinding(zoom, value: \.easeIn, edit: ZoomTimingEdit.easeIn),
                                range: 0...max(0, project.duration), suffix: "s", sliderLimit: 3)
                    NumberField(title: "Hold", value: segmentTimingBinding(zoom, value: \.hold, edit: ZoomTimingEdit.hold),
                                range: 0...max(0, project.duration), suffix: "s", sliderLimit: 5)
                    NumberField(title: "Zoom out", value: segmentTimingBinding(zoom, value: \.easeOut, edit: ZoomTimingEdit.easeOut),
                                range: 0...max(0, project.duration), suffix: "s", sliderLimit: 3)
                }
                .id(selected.id)
                .transition(.opacity)
            }
            VStack(alignment: .leading, spacing: 10) {
                DisclosureGroup("Exact timing") {
                    VStack(spacing: 9) {
                        NumberField(title: "Start", value: segmentTimingBinding(zoom, value: \.start, edit: ZoomTimingEdit.start), range: 0...max(0, project.duration), suffix: "s")
                        NumberField(title: "End", value: segmentTimingBinding(zoom, value: \.end, edit: ZoomTimingEdit.end), range: 0...max(0, project.duration), suffix: "s")
                        NumberField(title: "Total duration", value: segmentTimingBinding(zoom, value: \.duration, edit: ZoomTimingEdit.duration), range: 0...max(0, project.duration), suffix: "s")
                        if !selected.isInstant {
                            NumberField(title: "Zoom in ends", value: segmentTimingBinding(zoom, value: \.fullZoomStart, edit: ZoomTimingEdit.fullZoomAt), range: 0...max(0, project.duration), suffix: "s")
                                .help("Timeline position. Moving this boundary keeps the clip's start and end fixed.")
                            NumberField(title: "Zoom out starts", value: segmentTimingBinding(zoom, value: \.zoomOutStart, edit: ZoomTimingEdit.zoomOutAt), range: 0...max(0, project.duration), suffix: "s")
                                .help("Timeline position. Moving this boundary keeps the clip's start and end fixed.")
                        }
                    }
                    .id(selected.id)
                    .padding(.top, 6)
                }
                Divider()
                DisclosureGroup("Focus point") {
                    VStack(spacing: 10) {
                        LabeledSlider(value: zoom.targetX, range: 0...1, label: "Horizontal", suffix: "%", multiplier: 100, decimals: 0)
                        LabeledSlider(value: zoom.targetY, range: 0...1, label: "Vertical", suffix: "%", multiplier: 100, decimals: 0)
                    }.padding(.top, 6)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .padding(12)
            .background(StudioTheme.inset, in: RoundedRectangle(cornerRadius: 10))
            Button(role: .destructive) {
                project.zoomSegments.removeAll { $0.id == selected.id }
                selectedZoomID = nil
            } label: {
                Label("Remove zoom", systemImage: "trash")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(StudioTheme.red)
        } else {
            if hasMissingInteractionTrace {
                missingInteractionWarning
            }
            VStack(spacing: 11) {
                Image(systemName: "plus.magnifyingglass")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(StudioTheme.secondaryText)
                Text(LocalizedStringKey(project.zoomSegments.isEmpty ? "Add a zoom manually" : "Select a purple zoom block"))
                    .font(.system(size: 12, weight: .medium))
                Text("Or double-click the Zoom lane to add a manual camera move.")
                    .font(.system(size: 10))
                    .foregroundStyle(StudioTheme.secondaryText)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
        }
    }

    private func segmentTimingBinding(
        _ zoom: Binding<ZoomSegment>,
        value: KeyPath<ResolvedZoomTiming, Double>,
        edit: @escaping (Double) -> ZoomTimingEdit
    ) -> Binding<Double> {
        Binding(
            get: { ZoomTiming.resolve(zoom.wrappedValue, settings: project.settings)[keyPath: value] },
            set: { requested in
                let operation = edit(requested)
                let limit: Double
                switch operation {
                case .easeIn, .easeOut, .hold, .pacing:
                    limit = TimelineMath.zoomTimingLimit(for: zoom.wrappedValue, in: project)
                default:
                    limit = project.duration
                }
                zoom.wrappedValue = ZoomTiming.applying(operation, to: zoom.wrappedValue, projectDuration: limit, settings: project.settings)
            }
        )
    }

    private func backgroundDisplayName(_ path: String) -> String {
        if let catalog = BackgroundCatalog.bundled,
           let asset = catalog.assets.first(where: { catalog.fileURL(for: $0).path == path }) {
            return L10n.tr(asset.title)
        }
        return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    private var designInspector: some View {
        Group {
            InspectorSection("Background") {
                Picker("Background", selection: $project.settings.backgroundStyle) {
                    Text("None").tag(BackgroundStyle.none)
                    Text("Solid").tag(BackgroundStyle.solid)
                    Text("Gradient").tag(BackgroundStyle.gradient)
                    Text("Image").tag(BackgroundStyle.image)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("design.backgroundStyle")
                .help("No background uses the source aspect ratio without padding, corners or shadow.")
                if project.settings.backgroundStyle == .gradient {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 4),
                        spacing: 8
                    ) {
                        ForEach(BackgroundPreset.allCases) { preset in
                            Button {
                                project.settings.backgroundStyle = .gradient
                                project.settings.backgroundColor = preset.primaryHex
                                project.settings.secondaryBackgroundColor = preset.secondaryHex
                            } label: {
                                BackgroundPresetSwatch(
                                    preset: preset,
                                    isSelected: project.settings.backgroundStyle == .gradient
                                        && preset.matches(
                                            primary: project.settings.backgroundColor,
                                            secondary: project.settings.secondaryBackgroundColor
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .help(preset.title)
                            .accessibilityLabel("\(preset.title) background")
                        }
                    }
                }
                if project.settings.backgroundStyle == .image {
                    if let catalog = BackgroundCatalog.bundled, !catalog.assets.isEmpty {
                        Text("FOCUS STUDIO BACKGROUNDS")
                            .font(.system(size: 8, weight: .bold))
                            .tracking(0.55)
                            .foregroundStyle(StudioTheme.secondaryText)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                            ForEach(catalog.assets.prefix(showsAllBackgrounds ? catalog.assets.count : 6)) { asset in
                                let url = catalog.fileURL(for: asset)
                                Button {
                                    project.settings.backgroundImagePath = url.path
                                } label: {
                                    WallpaperSwatch(url: url, isSelected: project.settings.backgroundImagePath == url.path)
                                }
                                .buttonStyle(.plain)
                                .help(Text(verbatim: L10n.tr(asset.title)))
                                .accessibilityLabel(Text(verbatim: L10n.tr(asset.title)))
                            }
                        }
                        if catalog.assets.count > 6 {
                            Button {
                                showsAllBackgrounds.toggle()
                            } label: {
                                Label(showsAllBackgrounds ? LocalizedStringKey("Show fewer backgrounds") : LocalizedStringKey("Show all backgrounds"),
                                      systemImage: showsAllBackgrounds ? "chevron.up" : "chevron.down")
                            }
                            .font(.caption)
                            .buttonStyle(.plain)
                        }
                    }
                    if systemWallpapers.isEmpty {
                        Text("No readable macOS wallpapers were found on this Mac.")
                            .font(.system(size: 9))
                            .foregroundStyle(StudioTheme.secondaryText)
                    } else {
                        Text("MACOS WALLPAPERS")
                            .font(.system(size: 8, weight: .bold))
                            .tracking(0.55)
                            .foregroundStyle(StudioTheme.secondaryText)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 8) {
                                ForEach(Array(systemWallpapers.prefix(16))) { wallpaper in
                                    Button {
                                        project.settings.backgroundStyle = .image
                                        project.settings.backgroundImagePath = wallpaper.path
                                    } label: {
                                        WallpaperSwatch(
                                            url: wallpaper.url,
                                            isSelected: project.settings.backgroundImagePath == wallpaper.path
                                        )
                                        .frame(width: 82)
                                    }
                                    .buttonStyle(.plain)
                                    .help(wallpaper.displayName)
                                }
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        Button("Import image…") {
                            model.performEditorOperation {
                                if let path = await model.importBackgroundImage(for: project) {
                                    project.settings.backgroundStyle = .image
                                    project.settings.backgroundImagePath = path
                                }
                            }
                        }
                        if project.settings.backgroundImagePath != nil {
                            Button {
                                project.settings.backgroundImagePath = nil
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .help("Remove background image")
                        }
                    }
                    .font(.system(size: 9, weight: .medium))

                    if let path = project.settings.backgroundImagePath {
                        Text(verbatim: backgroundDisplayName(path))
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(StudioTheme.secondaryText)
                            .lineLimit(1)
                        LabeledSlider(
                            value: backgroundBlurBinding,
                            range: 0...60,
                            label: "Blur",
                            suffix: "px",
                            decimals: 0
                        )
                        LabeledSlider(
                            value: backgroundBrightnessBinding,
                            range: -0.5...0.35,
                            label: "Brightness",
                            suffix: "%",
                            multiplier: 100,
                            decimals: 0
                        )
                    }
                } else if project.settings.hasDecorativeBackground {
                    ColorPicker("Primary", selection: hexColorBinding($project.settings.backgroundColor))
                        .font(.system(size: 11))
                    if project.settings.backgroundStyle == .gradient {
                        ColorPicker("Secondary", selection: hexColorBinding($project.settings.secondaryBackgroundColor))
                            .font(.system(size: 11))
                    }
                }
            }
            if project.settings.hasDecorativeBackground {
                InspectorSection("Canvas") {
                    Picker("Aspect ratio", selection: $project.settings.aspectRatio) {
                        ForEach(CanvasAspectRatio.allCases, id: \.self) { ratio in
                            Text(LocalizedStringKey(ratio.title)).tag(ratio)
                        }
                    }
                    LabeledSlider(value: $project.settings.padding, range: 0...160, label: "Padding", suffix: "px", decimals: 0)
                    LabeledSlider(value: $project.settings.cornerRadius, range: 0...52, label: "Corners", suffix: "px", decimals: 0)
                    LabeledSlider(value: $project.settings.shadow, range: 0...0.8, label: "Shadow", suffix: "%", multiplier: 100, decimals: 0)
                }
            }
            InspectorSection("Content crop") {
                Picker("Preset", selection: cropPresetBinding) {
                    ForEach(ContentCropPreset.allCases) { preset in
                        Text(LocalizedStringKey(preset.title)).tag(preset)
                    }
                }
                LabeledSlider(
                    value: cropInsetBinding(\.top),
                    range: 0...0.30,
                    label: "Top",
                    suffix: "%",
                    multiplier: 100,
                    decimals: 0
                )
                DisclosureGroup("More edges") {
                    VStack(spacing: 9) {
                        LabeledSlider(
                            value: cropInsetBinding(\.leading),
                            range: 0...0.30,
                            label: "Left",
                            suffix: "%",
                            multiplier: 100,
                            decimals: 0
                        )
                        LabeledSlider(
                            value: cropInsetBinding(\.trailing),
                            range: 0...0.30,
                            label: "Right",
                            suffix: "%",
                            multiplier: 100,
                            decimals: 0
                        )
                        LabeledSlider(
                            value: cropInsetBinding(\.bottom),
                            range: 0...0.30,
                            label: "Bottom",
                            suffix: "%",
                            multiplier: 100,
                            decimals: 0
                        )
                    }
                    .padding(.top, 8)
                }
                .font(.system(size: 10, weight: .medium))

            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: project.settings.backgroundStyle)
    }

    private var cursorInspector: some View {
        Group {
            InspectorSection("Appearance") {
                Toggle("Show cursor", isOn: Binding(
                    get: { project.settings.resolvedShowCursor },
                    set: { project.settings.showCursor = $0 }
                ))
                .font(.system(size: 11))
                .accessibilityIdentifier("cursor.showCursor")
                .help("Hiding the pointer keeps click effects and zooms. It does not erase a pointer already baked into an imported video or screenshot.")
                cursorStyleGallery
                if project.settings.resolvedCursorAppearance.usesAccentTint {
                    // The Accent pointer inks itself from the click colour, whose
                    // only other control lives behind the Animate clicks toggle.
                    ColorPicker("Color", selection: hexColorBinding(clickAnimationBinding(\.colorHex)), supportsOpacity: false)
                        .font(.system(size: 11))
                        .disabled(!project.settings.resolvedShowCursor)
                }
                LabeledSlider(value: Binding(
                    get: { project.settings.resolvedCursorScale },
                    set: { project.settings.cursorScale = $0 }
                ), range: ProjectSettings.cursorScaleRange, label: "Size", suffix: "×", decimals: 2)
                .accessibilityIdentifier("cursor.size")
                .disabled(!project.settings.resolvedShowCursor)
                Picker("Cursor press", selection: pressStyleBinding) {
                    ForEach(ClickPressStyle.allCases, id: \.self) { style in
                        Text(LocalizedStringKey(style.title)).tag(style)
                    }
                }
                .accessibilityIdentifier("cursor.pressStyle")
                .disabled(!project.settings.resolvedShowCursor)
                if pressStyleBinding.wrappedValue != .none {
                    LabeledSlider(value: pressAmountBinding, range: 0...1, label: "Press amount", suffix: "%", multiplier: 100, decimals: 0)
                        .disabled(!project.settings.resolvedShowCursor)
                }
                Toggle("Hide cursor while idle", isOn: $project.settings.hideIdleCursor)
                    .font(.system(size: 11))
                    .disabled(!project.settings.resolvedShowCursor)
            }
            InspectorSection("Click feedback") {
                Toggle("Animate clicks", isOn: $project.settings.showClickRing)
                    .font(.system(size: 11))
                    .accessibilityIdentifier("cursor.animateClicks")
                if project.settings.showClickRing {
                    Picker("Effect", selection: clickAnimationBinding(\.style)) {
                        ForEach(ClickAnimationStyle.allCases, id: \.self) { style in
                            Text(LocalizedStringKey(style.title)).tag(style)
                        }
                    }
                    .accessibilityIdentifier("cursor.clickEffect")
                    ColorPicker("Color", selection: hexColorBinding(clickAnimationBinding(\.colorHex)), supportsOpacity: false)
                        .font(.system(size: 11))
                    LabeledSlider(value: clickAnimationBinding(\.size), range: 0.4...2.5, label: "Effect size", suffix: "×", decimals: 2)
                    LabeledSlider(value: clickAnimationBinding(\.duration), range: 0.25...1.5, label: "Duration", suffix: "s", decimals: 2)
                    LabeledSlider(value: clickAnimationBinding(\.intensity), range: 0...1, label: "Intensity", suffix: "%", multiplier: 100, decimals: 0)
                }
                Text(LocalizedStringKey(project.clickEvents.isEmpty
                     ? "This recording has no captured clicks. Enable Input Monitoring before recording to capture clicks in other apps."
                     : "Feedback stays at each click location. Play or scrub to a click to preview your changes."))
                    .font(.system(size: 9))
                    .foregroundStyle(StudioTheme.secondaryText)
                    .lineSpacing(2)
            }
            InspectorSection("Movement") {
                Picker("Smoothing", selection: $project.settings.cursorAnimation) {
                    ForEach(CursorAnimationStyle.allCases, id: \.self) { style in
                        Text(LocalizedStringKey(style.rawValue.capitalized)).tag(style)
                    }
                }
                .disabled(!project.settings.resolvedShowCursor)
            }
        }
    }

    private var videoTimeline: DemoVideoTimeline? { try? DemoVideoTimeline(project: project) }

    private var selectedVideoPlacement: DemoVideoClipPlacement? {
        videoTimeline?.placements.first { $0.clip.id == selectedClipID }
    }

    private func syncVideoDrafts() {
        guard tool == .video, let timeline = videoTimeline, !timeline.placements.isEmpty else { return }
        let placement = timeline.placements.first { $0.clip.id == selectedClipID }
            ?? timeline.placements.first { currentTime >= $0.start && currentTime < $0.end }
            ?? timeline.placements[0]
        if selectedClipID != placement.clip.id { selectedClipID = placement.clip.id }
        trimStartDraft = placement.clip.sourceStart
        trimEndDraft = placement.clip.sourceEnd
        sourceAudioDraft = placement.clip.sourceAudioVolume
        imageDurationDraft = placement.clip.duration
        let transition = timeline.transition(after: placement.clip.id)
        transitionDurationDraft = transition.map { $0.preset == .cut ? 0.5 : $0.duration } ?? 0.5
        transitionOutgoingDraft = transition?.preset == .cut ? 0.25 : transition?.resolvedOutgoingDuration ?? 0.25
        transitionIncomingDraft = transition?.preset == .cut ? 0.25 : transition?.resolvedIncomingDuration ?? 0.25
        transitionOutgoingCurveDraft = transition?.resolvedOutgoingCurve ?? .linear
        transitionIncomingCurveDraft = transition?.resolvedIncomingCurve ?? .linear
    }

    private func maximumTransitionDuration(after index: Int, in timeline: DemoVideoTimeline) -> Double {
        max(0, min(2, 2 * min(maximumTransitionOutgoing(after: index, in: timeline),
                              maximumTransitionIncoming(after: index, in: timeline))))
    }

    private func maximumTransitionOutgoing(after index: Int, in timeline: DemoVideoTimeline) -> Double {
        guard index >= 0, index + 1 < timeline.clips.count else { return 0 }
        let priorIncoming = index > 0 ? timeline.transitions[index - 1].resolvedIncomingDuration : 0
        return max(0, min(2, timeline.clips[index].duration - priorIncoming))
    }

    private func maximumTransitionIncoming(after index: Int, in timeline: DemoVideoTimeline) -> Double {
        guard index >= 0, index + 1 < timeline.clips.count else { return 0 }
        let nextOutgoing = index + 1 < timeline.transitions.count
            ? timeline.transitions[index + 1].resolvedOutgoingDuration : 0
        return max(0, min(2, timeline.clips[index + 1].duration - nextOutgoing))
    }

    private func canApplyTransitionParameters(_ transition: DemoVideoTransition,
                                              after index: Int, in timeline: DemoVideoTimeline) -> Bool {
        let total = transitionOutgoingDraft + transitionIncomingDraft
        guard transition.preset != .cut,
              transitionOutgoingDraft.isFinite, transitionIncomingDraft.isFinite,
              transitionOutgoingDraft >= 0, transitionIncomingDraft >= 0,
              (0.1...2).contains(total),
              transitionOutgoingDraft <= maximumTransitionOutgoing(after: index, in: timeline) + 0.000_001,
              transitionIncomingDraft <= maximumTransitionIncoming(after: index, in: timeline) + 0.000_001 else {
            return false
        }
        return abs(transitionOutgoingDraft - transition.resolvedOutgoingDuration) > 0.001
            || abs(transitionIncomingDraft - transition.resolvedIncomingDuration) > 0.001
            || transitionOutgoingCurveDraft != transition.resolvedOutgoingCurve
            || transitionIncomingCurveDraft != transition.resolvedIncomingCurve
    }

    @ViewBuilder
    private var transitionCurveOptions: some View {
        Text("Linear").tag(DemoTransitionCurve.linear)
        Text("Smooth").tag(DemoTransitionCurve.smooth)
        Text("Ease in").tag(DemoTransitionCurve.easeIn)
        Text("Ease out").tag(DemoTransitionCurve.easeOut)
    }

    @ViewBuilder
    private var videoInspector: some View {
        if let timeline = videoTimeline {
            InspectorDisclosureSection("Media library",
                                       detail: L10n.format("%lld items", (project.mediaAssets ?? []).count),
                                       isExpanded: $isMediaLibraryExpanded) {
                EditorMediaLibraryView(
                    assets: project.mediaAssets ?? [],
                    sharedAssets: model.globalMediaAssets,
                    isImporting: isImportingMedia,
                    onImport: onImportMedia,
                    onCreateWithAI: onCreateMediaWithAI,
                    onInsert: onInsertMedia,
                    onImportShared: onImportSharedMedia,
                    onSaveShared: onSaveMediaToShared
                )
            }
            InspectorSection("Video clips") {
                Picker("Selected clip", selection: $selectedClipID) {
                    ForEach(Array(timeline.placements.enumerated()), id: \.element.clip.id) { index, placement in
                        Text(L10n.format("Clip %lld · %.2f s", index + 1, placement.duration))
                            .tag(Optional(placement.clip.id))
                    }
                }
                .font(.system(size: 11))
                .accessibilityIdentifier("video.selectedClip")

                HStack(spacing: 8) {
                    EditorPlaybackTimeReader(clock: playbackClock) { time in
                        Button {
                            guard let placement = timeline.placements.first(where: {
                                currentTime > $0.start + 0.1 && currentTime < $0.end - 0.1
                            }) else { return }
                            selectedClipID = placement.clip.id
                            onVideoEdit(.split(clipID: placement.clip.id, at: currentTime))
                        } label: { Label("Split at playhead", systemImage: "scissors") }
                            .disabled(!timeline.placements.contains {
                                time > $0.start + 0.1 && time < $0.end - 0.1
                            })
                            .accessibilityIdentifier("video.split")
                    }
                    Button(action: onUndoVideoEdit) {
                        Label("Undo", systemImage: "arrow.uturn.backward")
                    }
                    .labelStyle(.iconOnly)
                    .help(Text("Undo"))
                    .disabled(!canUndoVideoEdit)
                    .accessibilityIdentifier("video.undo")
                    Button(action: onRedoVideoEdit) {
                        Label("Redo", systemImage: "arrow.uturn.forward")
                    }
                    .labelStyle(.iconOnly)
                    .help(Text("Redo"))
                    .disabled(!canRedoVideoEdit)
                    .accessibilityIdentifier("video.redo")
                }
                .buttonStyle(.bordered)
                .font(.system(size: 10, weight: .medium))
                .disabled(isVideoEditing)
            }

            if let placement = selectedVideoPlacement,
               let index = timeline.placements.firstIndex(where: { $0.clip.id == placement.clip.id }) {
                let selectedAsset = timeline.asset(for: placement.clip)
                let sourceBounds = timeline.sourceBounds(for: placement.clip)
                InspectorSection("Trim and arrange") {
                    Text(L10n.format("On timeline %@–%@", placement.start.editorTimecode, placement.end.editorTimecode))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(StudioTheme.secondaryText)
                    if selectedAsset?.kind == .image {
                        Text("Still image")
                            .font(.system(size: 10, weight: .medium))
                        NumberField(title: "Duration", value: $imageDurationDraft,
                                    range: 0.1...120, suffix: "s")
                        Button("Apply duration") {
                            onVideoEdit(.setImageDuration(clipID: placement.clip.id,
                                                           duration: imageDurationDraft))
                        }
                        .disabled(isVideoEditing || !imageDurationDraft.isFinite
                                  || !(0.1...120).contains(imageDurationDraft)
                                  || abs(imageDurationDraft - placement.clip.duration) < 0.001)
                        .accessibilityIdentifier("video.applyImageDuration")
                    } else {
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Source in").font(.system(size: 9))
                            TextField("In", value: $trimStartDraft, format: .number.precision(.fractionLength(3)))
                                .textFieldStyle(.roundedBorder)
                                .accessibilityIdentifier("video.trimIn")
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Source out").font(.system(size: 9))
                            TextField("Out", value: $trimEndDraft, format: .number.precision(.fractionLength(3)))
                                .textFieldStyle(.roundedBorder)
                                .accessibilityIdentifier("video.trimOut")
                        }
                    }
                    .font(.system(size: 10, design: .monospaced))
                    Button("Apply trim") {
                        onVideoEdit(.trim(clipID: placement.clip.id,
                                          sourceStart: trimStartDraft,
                                          sourceEnd: trimEndDraft))
                    }
                    .disabled(isVideoEditing || !trimStartDraft.isFinite || !trimEndDraft.isFinite
                              || trimStartDraft < sourceBounds.lowerBound
                              || trimEndDraft > sourceBounds.upperBound
                              || trimEndDraft - trimStartDraft < 0.1
                              || (abs(trimStartDraft - placement.clip.sourceStart) < 0.001
                                  && abs(trimEndDraft - placement.clip.sourceEnd) < 0.001))
                    .accessibilityIdentifier("video.applyTrim")
                    }

                    Menu {
                        Button("Move left") { onVideoEdit(.move(clipID: placement.clip.id, toIndex: index - 1)) }
                            .disabled(isVideoEditing || index == 0)
                        Button("Move right") { onVideoEdit(.move(clipID: placement.clip.id, toIndex: index + 1)) }
                            .disabled(isVideoEditing || index + 1 >= timeline.clips.count)
                        Divider()
                        Button(role: .destructive) { onVideoEdit(.delete(clipID: placement.clip.id)) } label: {
                            Label("Remove clip", systemImage: "trash")
                        }
                        .disabled(isVideoEditing || timeline.clips.count == 1)
                    } label: {
                        Label("Clip actions", systemImage: "ellipsis.circle")
                    }
                    .accessibilityIdentifier("video.clipActions")
                }

                if selectedAsset?.kind != .image {
                    Button {
                        let request = [
                            L10n.tr("Visual change I want for this clip: [describe here]"),
                            L10n.format("Project ID: %@\nClip ID: %@", project.id.uuidString, placement.clip.id.uuidString),
                            L10n.tr("Use prepare_clip_ai_reference with these exact IDs to prepare a non-destructive reference. Suggest 2–3 visual treatments that keep real product UI and source audio separate from generated visuals. Do not call paid generation or alter the original clip until I confirm the treatment, video model and estimated price."),
                        ].joined(separator: "\n\n")
                        AssistantDraftRouter.shared.queue(request)
                        onCreateMediaWithAI()
                    } label: {
                        Label("AI optimize this clip", systemImage: "sparkles.rectangle.stack")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isVideoEditing || model.assistantSession.isRunning || model.assistantSession.pendingConfirmation != nil)
                    .accessibilityIdentifier("video.aiOptimizeClip")
                    InspectorDisclosureSection("Clip sound",
                                               detail: "\(Int((placement.clip.sourceAudioVolume * 100).rounded()))%",
                                               isExpanded: $isClipSoundExpanded) {
                        LabeledSlider(value: $sourceAudioDraft, range: 0...2,
                                      label: "Volume", suffix: "%", multiplier: 100, decimals: 0)
                        Button("Apply volume") {
                            onVideoEdit(.setClipAudio(clipID: placement.clip.id, volume: sourceAudioDraft))
                        }
                        .disabled(isVideoEditing || abs(sourceAudioDraft - placement.clip.sourceAudioVolume) < 0.001)
                        .accessibilityIdentifier("video.applyVolume")
                    }
                }

                if index + 1 < timeline.clips.count {
                    let transition = timeline.transition(after: placement.clip.id)
                    let maximum = maximumTransitionDuration(after: index, in: timeline)
                    InspectorSection("Transition after clip") {
                        Picker("Style", selection: Binding<DemoTransitionPreset>(
                            get: { videoTimeline?.transition(after: placement.clip.id)?.preset ?? .cut },
                            set: { preset in
                                if preset == .cut {
                                    onVideoEdit(.setTransition(fromClipID: placement.clip.id, preset: .cut, duration: 0))
                                } else if let transition, transition.preset != .cut {
                                    // A style change should keep the timing and curves
                                    // already chosen for this join.
                                    onVideoEdit(.setTransitionParameters(
                                        fromClipID: placement.clip.id,
                                        preset: preset,
                                        outgoingDuration: transition.resolvedOutgoingDuration,
                                        incomingDuration: transition.resolvedIncomingDuration,
                                        outgoingCurve: transition.resolvedOutgoingCurve,
                                        incomingCurve: transition.resolvedIncomingCurve))
                                } else {
                                    let length = min(maximum, max(0.1, transitionDurationDraft))
                                    onVideoEdit(.setTransition(fromClipID: placement.clip.id, preset: preset, duration: length))
                                }
                            }
                        )) {
                            Text("Cut").tag(DemoTransitionPreset.cut)
                            Text("Fade to black").tag(DemoTransitionPreset.fadeToBlack)
                            Text("Flash").tag(DemoTransitionPreset.flash)
                        }
                        .disabled(isVideoEditing || (maximum < 0.1 && transition?.preset == .cut))
                        .accessibilityIdentifier("video.transitionPreset")
                        if let transition, transition.preset != .cut {
                            InspectorDisclosureSection("Fine tune transition",
                                                       detail: L10n.format("%.2f s", transition.duration),
                                                       isExpanded: $isTransitionDetailExpanded) {
                                LabeledSlider(value: $transitionOutgoingDraft,
                                              range: 0...max(0.001, min(maximumTransitionOutgoing(after: index, in: timeline),
                                                                        2 - transitionIncomingDraft)),
                                              label: "Exit", suffix: "s", decimals: 2)
                                    .accessibilityIdentifier("video.transitionExit")
                                LabeledSlider(value: $transitionIncomingDraft,
                                              range: 0...max(0.001, min(maximumTransitionIncoming(after: index, in: timeline),
                                                                        2 - transitionOutgoingDraft)),
                                              label: "Entrance", suffix: "s", decimals: 2)
                                    .accessibilityIdentifier("video.transitionEntrance")
                                Picker("Exit curve", selection: $transitionOutgoingCurveDraft) {
                                    transitionCurveOptions
                                }
                                .accessibilityIdentifier("video.transitionExitCurve")
                                Picker("Entry curve", selection: $transitionIncomingCurveDraft) {
                                    transitionCurveOptions
                                }
                                .accessibilityIdentifier("video.transitionEntryCurve")
                                Button("Apply transition") {
                                    onVideoEdit(.setTransitionParameters(
                                        fromClipID: placement.clip.id,
                                        preset: transition.preset,
                                        outgoingDuration: transitionOutgoingDraft,
                                        incomingDuration: transitionIncomingDraft,
                                        outgoingCurve: transitionOutgoingCurveDraft,
                                        incomingCurve: transitionIncomingCurveDraft))
                                }
                                .disabled(isVideoEditing || !canApplyTransitionParameters(transition,
                                                                                          after: index, in: timeline))
                                .accessibilityIdentifier("video.applyTransitionDuration")
                            }
                        }
                    }
                }
            }
        } else {
            Label("Video timeline unavailable", systemImage: "exclamationmark.triangle")
                .foregroundStyle(StudioTheme.warning)
        }
    }

    private var audioInspector: some View {
        Group {
            InspectorSection("Product demo mix") {
                if project.settings.productDemoAudio == nil {
                    Label("Nothing has been added", systemImage: "checkmark.shield")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(StudioTheme.secondaryText)
                    Button {
                        project.settings.productDemoAudio = ProductDemoAudioSettings()
                    } label: {
                        Label("Add music or effects", systemImage: "plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button(role: .destructive) {
                        project.settings.productDemoAudio = nil
                    } label: {
                        Label("Remove added audio", systemImage: "trash")
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                }
            }

            EditorVoiceoverSection(project: $project, insertionTime: { playbackClock.time }, pausePlayback: onPausePlayback)

            if project.settings.productDemoAudio != nil {
                InspectorSection("Captured audio") {
                    LabeledSlider(
                        value: audioBinding(\.sourceAudioVolume),
                        range: 0...2,
                        label: "Original",
                        suffix: "%",
                        multiplier: 100,
                        decimals: 0
                    )
                }

                InspectorSection("Background music") {
                    HStack(spacing: 7) {
                        Image(systemName: "music.note")
                            .foregroundStyle(StudioTheme.purple)
                        Text(backgroundMusicName)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                        Spacer()
                    }

                    VStack(spacing: 6) {
                        ForEach(model.bundledMusicAssets) { asset in
                            Button {
                                selectBackgroundMusic(asset)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: isSelectedMusic(asset) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(isSelectedMusic(asset) ? StudioTheme.purple : StudioTheme.secondaryText)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(LocalizedStringKey(asset.title))
                                            .font(.system(size: 9, weight: .semibold))
                                        Text(LocalizedStringKey(asset.mood))
                                            .font(.system(size: 8))
                                            .foregroundStyle(StudioTheme.secondaryText)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(asset.durationSeconds.formatted(.number.precision(.fractionLength(0))) + "s")
                                        .font(.system(size: 8, design: .monospaced))
                                        .foregroundStyle(StudioTheme.secondaryText)
                                }
                                .padding(.horizontal, 8)
                                .frame(height: 38)
                                .background((isSelectedMusic(asset) ? StudioTheme.controlPressed : StudioTheme.inset))
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 8) {
                        Button("Import…") {
                            model.performEditorOperation {
                                if let path = await model.importBackgroundMusic(for: project) {
                                    var audio = project.settings.resolvedProductDemoAudio
                                    audio.backgroundMusicPath = path
                                    project.settings.productDemoAudio = audio
                                }
                            }
                        }
                        if project.settings.resolvedProductDemoAudio.backgroundMusicPath != nil {
                            Button {
                                var audio = project.settings.resolvedProductDemoAudio
                                audio.backgroundMusicPath = nil
                                project.settings.productDemoAudio = audio
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .help("Remove background music")
                        }
                    }
                    .font(.system(size: 9, weight: .medium))

                    LabeledSlider(
                        value: audioBinding(\.backgroundMusicVolume),
                        range: 0...0.65,
                        label: "Music",
                        suffix: "%",
                        multiplier: 100,
                        decimals: 0
                    )
                    LabeledSlider(
                        value: audioBinding(\.backgroundMusicFadeIn),
                        range: 0...4,
                        label: "Fade in",
                        suffix: "s",
                        decimals: 1
                    )
                    LabeledSlider(
                        value: audioBinding(\.backgroundMusicFadeOut),
                        range: 0...5,
                        label: "Fade out",
                        suffix: "s",
                        decimals: 1
                    )
                }

                InspectorSection("Sound effects") {
                    Toggle("Click confirmation", isOn: audioBinding(\.clickSoundEnabled))
                        .font(.system(size: 11))
                    if project.settings.resolvedProductDemoAudio.clickSoundEnabled {
                        Picker("Sound", selection: clickSoundAssetBinding) {
                            ForEach(clickSoundAssets) { asset in
                                Text(LocalizedStringKey(asset.title)).tag(asset.id)
                            }
                        }
                        LabeledSlider(
                            value: audioBinding(\.clickSoundVolume),
                            range: 0...1,
                            label: "Click",
                            suffix: "%",
                            multiplier: 100,
                            decimals: 0
                        )
                    }
                    Toggle("Zoom whoosh", isOn: audioBinding(\.zoomTransitionSoundEnabled))
                        .font(.system(size: 11))
                    if project.settings.resolvedProductDemoAudio.zoomTransitionSoundEnabled {
                        if let asset = zoomSoundAsset {
                            HStack(spacing: 6) {
                                Image(systemName: "waveform")
                                Text(LocalizedStringKey(asset.title))
                                Spacer()
                                Text(LocalizedStringKey(asset.mood))
                                    .foregroundStyle(StudioTheme.secondaryText)
                            }
                            .font(.system(size: 9))
                        }
                        LabeledSlider(
                            value: audioBinding(\.zoomTransitionSoundVolume),
                            range: 0...1,
                            label: "Whoosh",
                            suffix: "%",
                            multiplier: 100,
                            decimals: 0
                        )
                    }
                }
            }
        }
    }

    private var animationInspector: some View {
        Group {
            InspectorSection("Screen animation") {
                Button("Apply relaxed pacing") {
                    var updated = project
                    TimelineMath.applyRelaxedZoomPacing(in: &updated)
                    project = updated
                }
                .controlSize(.small)
                .help("Retimes automatic zooms. Manual edits stay as they are. You can undo this change.")
                .accessibilityIdentifier("animation.relaxedPacing")
                Picker("Style", selection: $project.settings.screenAnimation) {
                    ForEach(ScreenAnimationStyle.allCases, id: \.self) { style in
                        Text(LocalizedStringKey(style.title)).tag(style)
                    }
                }
                LabeledSlider(value: zoomTimingBinding(\.zoomEaseIn), range: 0.05...1, label: "Zoom in", suffix: "s", decimals: 2)
                LabeledSlider(value: zoomHoldBinding, range: 0.2...3, label: "Hold at full zoom", suffix: "s", decimals: 2)
                LabeledSlider(value: zoomTimingBinding(\.zoomEaseOut), range: 0.05...1.4, label: "Zoom out", suffix: "s", decimals: 2)
                LabeledSlider(value: zoomChainGapBinding, range: 0...ProjectSettings.maximumZoomChainGap, label: "Link nearby clicks", suffix: "s", decimals: 1)
                LabeledSlider(value: zoomFollowBinding, range: 0...1, label: "Follow cursor", suffix: "%", multiplier: 100, decimals: 0)
                LabeledSlider(value: Binding(
                    get: { project.settings.resolvedZoomFollowSpeed },
                    set: { project.settings.zoomFollowSpeed = $0 }
                ), range: ProjectSettings.zoomFollowSpeedRange, label: "Follow speed", suffix: "×", decimals: 2)
                .disabled(project.settings.resolvedZoomFollowsCursor == 0)
                .accessibilityIdentifier("animation.zoomFollowSpeed")
            }
            InspectorSection("Typing focus") {
                Toggle("Hold zoom while typing", isOn: typingZoomBinding(\.enabled))
                    .font(.system(size: 11))
                    .accessibilityIdentifier("animation.holdWhileTyping")
                if project.settings.resolvedTypingZoom.enabled {
                    LabeledSlider(value: typingZoomBinding(\.idleDelay), range: 0.4...5, label: "Wait after typing", suffix: "s", decimals: 1)
                }
                if hasMissingInteractionTrace {
                    missingInteractionWarning
                } else {
                    Text(LocalizedStringKey((project.typingActivity ?? []).isEmpty
                         ? "No typing activity was captured in this recording. You can extend a zoom block manually on the timeline; new recordings capture typing timing with Accessibility enabled."
                         : "Keep the input in focus until typing pauses, then ease back out. Changes rebuild automatic zooms and preserve your manual blocks."))
                        .font(.system(size: 9))
                        .foregroundStyle(StudioTheme.secondaryText)
                        .lineSpacing(2)
                }
            }
            InspectorSection("Motion") {
                LabeledSlider(value: $project.settings.motionBlur, range: 0...1, label: "Motion blur", suffix: "%", multiplier: 100, decimals: 0)
            }
        }
    }

    private var exportInspector: some View {
        Group {
            InspectorSection("Video") {
                Picker("Resolution", selection: $project.settings.exportWidth) {
                    Text("1280p").tag(1280)
                    Text("1920p").tag(1920)
                    Text("2560p").tag(2560)
                    Text("3840p").tag(3840)
                }
                Picker("Frame rate", selection: $project.settings.frameRate) {
                    Text("24 fps").tag(24)
                    Text("30 fps").tag(30)
                    Text("60 fps").tag(60)
                }
            }
            Text("Exports H.264 MP4 with the current music, effects, source-audio mix, zooms, and design. All processing happens locally.")
                .font(.system(size: 10))
                .foregroundStyle(StudioTheme.secondaryText)
                .lineSpacing(2)
        }
    }

    private func audioBinding<Value>(
        _ keyPath: WritableKeyPath<ProductDemoAudioSettings, Value>
    ) -> Binding<Value> {
        Binding(
            get: { project.settings.resolvedProductDemoAudio[keyPath: keyPath] },
            set: { newValue in
                var audio = project.settings.resolvedProductDemoAudio
                audio[keyPath: keyPath] = newValue
                project.settings.productDemoAudio = audio
            }
        )
    }

    private var backgroundMusicName: String {
        guard let path = project.settings.resolvedProductDemoAudio.backgroundMusicPath else {
            return "No music selected"
        }
        return URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    }

    private var backgroundBlurBinding: Binding<Double> {
        Binding(
            get: { project.settings.resolvedBackgroundBlur },
            set: { project.settings.backgroundBlur = $0 }
        )
    }

    private var backgroundBrightnessBinding: Binding<Double> {
        Binding(
            get: { project.settings.resolvedBackgroundBrightness },
            set: { project.settings.backgroundBrightness = $0 }
        )
    }

    private var cursorAppearanceBinding: Binding<CursorAppearance> {
        Binding(
            get: { project.settings.resolvedCursorAppearance },
            set: { project.settings.cursorAppearance = $0 }
        )
    }

    /// Choosing `None` switches the pointer reaction off through the original
    /// flag, so projects written before press styles keep the same meaning.
    private var pressStyleBinding: Binding<ClickPressStyle> {
        Binding(
            get: { project.settings.resolvedClickAnimation.resolvedPressStyle },
            set: { style in
                var settings = project.settings.resolvedClickAnimation
                settings.pressCursor = style != .none
                if style != .none { settings.pressStyle = style }
                project.settings.clickAnimation = settings
            }
        )
    }

    private var pressAmountBinding: Binding<Double> {
        Binding(
            get: { project.settings.resolvedClickAnimation.resolvedPressAmount },
            set: { value in
                var settings = project.settings.resolvedClickAnimation
                settings.pressAmount = value
                project.settings.clickAnimation = settings
            }
        )
    }

    private var cursorStyleGallery: some View {
        VStack(alignment: .leading, spacing: 7) {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 3),
                spacing: 7
            ) {
                ForEach(CursorAppearance.allCases, id: \.self) { appearance in
                    Button {
                        cursorAppearanceBinding.wrappedValue = appearance
                        // Choosing a pointer that is switched off would be a
                        // control that visibly does nothing.
                        if !project.settings.resolvedShowCursor { project.settings.showCursor = true }
                    } label: {
                        CursorStyleSwatch(
                            appearance: appearance,
                            tintHex: project.settings.resolvedClickAnimation.colorHex,
                            isSelected: project.settings.resolvedCursorAppearance == appearance
                        )
                    }
                    .buttonStyle(.plain)
                    .help(LocalizedStringKey(appearance.title))
                    .accessibilityLabel(Text(LocalizedStringKey(appearance.title)))
                    .accessibilityIdentifier("cursor.style.\(appearance.rawValue)")
                }
            }
            Text(LocalizedStringKey(project.settings.resolvedCursorAppearance.title))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(StudioTheme.secondaryText)
        }
        .accessibilityIdentifier("cursor.styleGallery")
    }

    private func clickAnimationBinding<Value>(
        _ keyPath: WritableKeyPath<ClickAnimationSettings, Value>
    ) -> Binding<Value> {
        Binding(
            get: { project.settings.resolvedClickAnimation[keyPath: keyPath] },
            set: { value in
                var settings = project.settings.resolvedClickAnimation
                settings[keyPath: keyPath] = value
                project.settings.clickAnimation = settings
            }
        )
    }

    private var clickSoundAssets: [AudioAssetCatalog.Asset] {
        let preferred = model.bundledSoundEffectAssets.filter { $0.id != "zoom-whoosh" }
        return preferred.isEmpty ? model.bundledSoundEffectAssets : preferred
    }

    private var zoomSoundAsset: AudioAssetCatalog.Asset? {
        model.bundledSoundEffectAssets.first { $0.id == "zoom-whoosh" }
    }

    private var clickSoundAssetBinding: Binding<String> {
        Binding(
            get: {
                let current = project.settings.resolvedProductDemoAudio.clickSoundPath
                return clickSoundAssets.first(where: {
                    model.bundledAudioPath(for: $0) == current
                })?.id ?? clickSoundAssets.first?.id ?? ""
            },
            set: { id in
                guard let asset = clickSoundAssets.first(where: { $0.id == id }),
                      let path = model.bundledAudioPath(for: asset)
                else { return }
                var audio = project.settings.resolvedProductDemoAudio
                audio.clickSoundPath = path
                audio.clickSoundVolume = asset.suggestedVolume
                project.settings.productDemoAudio = audio
            }
        )
    }

    private func selectBackgroundMusic(_ asset: AudioAssetCatalog.Asset) {
        guard let path = model.bundledAudioPath(for: asset) else { return }
        var audio = project.settings.resolvedProductDemoAudio
        audio.backgroundMusicPath = path
        audio.backgroundMusicVolume = asset.suggestedVolume
        project.settings.productDemoAudio = audio
    }

    private func isSelectedMusic(_ asset: AudioAssetCatalog.Asset) -> Bool {
        guard let path = model.bundledAudioPath(for: asset) else { return false }
        return project.settings.resolvedProductDemoAudio.backgroundMusicPath == path
    }

    private var zoomHoldBinding: Binding<Double> {
        Binding(
            get: { project.settings.zoomHold },
            set: { newValue in
                var updated = project
                TimelineMath.setAutomaticZoomTiming(in: &updated, hold: newValue)
                project = updated
            }
        )
    }

    @ViewBuilder
    private func segmentFollowSpeedControl(_ segment: ZoomSegment) -> some View {
        let override = Binding<Double?>(
            get: { project.zoomSegments.first { $0.id == segment.id }?.zoomFollowSpeed },
            set: { value in
                guard let index = project.zoomSegments.firstIndex(where: { $0.id == segment.id }) else { return }
                // Speed alone leaves an automatic cue's timing and entrance intact.
                project.zoomSegments[index].zoomFollowSpeed = value
            }
        )
        if project.settings.resolvedZoomFollowsCursor == 0 {
            Button("Enable project follow") {
                project.settings.zoomFollowsCursor = ProjectSettings.defaultZoomFollowsCursor
            }
            .controlSize(.small)
            .accessibilityIdentifier("editor.enableProjectFollow")
        } else {
            let projectSpeed = project.settings.resolvedZoomFollowSpeed
            let speed = Binding<Double>(
                get: {
                    project.zoomSegments.first { $0.id == segment.id }?
                        .resolvedZoomFollowSpeed(settings: project.settings) ?? projectSpeed
                },
                set: { override.wrappedValue = $0 }
            )
            HStack {
                Text("Follow speed")
                Spacer()
                Text("\(speed.wrappedValue, specifier: "%.2f")×")
                    .monospacedDigit()
                    .foregroundStyle(StudioTheme.secondaryText)
            }.font(.system(size: 11))
            Picker("Follow speed", selection: Binding(
                get: { override.wrappedValue != nil },
                set: { custom in override.wrappedValue = custom ? (override.wrappedValue ?? projectSpeed) : nil }
            )) {
                Text("Project · \(projectSpeed, specifier: "%.2f")×").tag(false)
                Text("This zoom").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .accessibilityIdentifier("editor.zoomFollowSpeedMode")
            Slider(value: speed, in: ProjectSettings.zoomFollowSpeedRange, step: 0.05)
                .controlSize(.small)
                .accessibilityLabel(Text("Follow speed"))
                .accessibilityValue(Text("\(speed.wrappedValue, specifier: "%.2f")×"))
                .accessibilityIdentifier("editor.zoomFollowSpeed")
                .help("Adjust this zoom only. Select Project to restore its default.")
        }
    }

    private var zoomFollowBinding: Binding<Double> {
        Binding(
            get: { project.settings.resolvedZoomFollowsCursor },
            set: { project.settings.zoomFollowsCursor = $0 }
        )
    }

    private var zoomChainGapBinding: Binding<Double> {
        Binding(
            get: { project.settings.resolvedZoomChainGap },
            set: { value in
                project.settings.zoomChainGap = value
                // Chaining only changes how automatic cues are grouped; manual
                // blocks are preserved by regeneration.
                TimelineMath.regenerateAutomaticZoomSegments(in: &project)
            }
        )
    }

    private func zoomTimingBinding(_ keyPath: WritableKeyPath<ProjectSettings, Double>) -> Binding<Double> {
        Binding(
            get: { project.settings[keyPath: keyPath] },
            set: { value in
                var updated = project
                TimelineMath.setAutomaticZoomTiming(in: &updated,
                    easeIn: keyPath == \ProjectSettings.zoomEaseIn ? value : nil,
                    easeOut: keyPath == \ProjectSettings.zoomEaseOut ? value : nil)
                project = updated
            }
        )
    }

    private func typingZoomBinding<Value>(_ keyPath: WritableKeyPath<TypingZoomSettings, Value>) -> Binding<Value> {
        Binding(
            get: { project.settings.resolvedTypingZoom[keyPath: keyPath] },
            set: { value in
                var settings = project.settings.resolvedTypingZoom
                settings[keyPath: keyPath] = value
                project.settings.typingZoom = settings.sanitized
                if !(project.typingActivity ?? []).isEmpty {
                    TimelineMath.regenerateAutomaticZoomSegments(in: &project)
                }
            }
        )
    }

    private var cropPresetBinding: Binding<ContentCropPreset> {
        Binding(
            get: {
                let crop = project.settings.sourceCropInsets?.sanitized ?? SourceCropInsets()
                if crop.isEffectivelyEmpty { return .fullWindow }
                if ContentCropPreset.chrome.matches(crop) { return .chrome }
                if ContentCropPreset.safari.matches(crop) { return .safari }
                return .custom
            },
            set: { preset in
                switch preset {
                case .fullWindow:
                    project.settings.sourceCropInsets = nil
                case .chrome:
                    project.settings.sourceCropInsets = .chromeContent
                case .safari:
                    project.settings.sourceCropInsets = .safariContent
                case .custom:
                    if project.settings.sourceCropInsets?.isEffectivelyEmpty != false {
                        project.settings.sourceCropInsets = SourceCropInsets(top: 0.08)
                    }
                }
            }
        )
    }

    private func cropInsetBinding(
        _ keyPath: WritableKeyPath<SourceCropInsets, Double>
    ) -> Binding<Double> {
        Binding(
            get: {
                (project.settings.sourceCropInsets?.sanitized ?? SourceCropInsets())[keyPath: keyPath]
            },
            set: { newValue in
                var crop = project.settings.sourceCropInsets?.sanitized ?? SourceCropInsets()
                crop[keyPath: keyPath] = newValue
                crop = crop.sanitized
                project.settings.sourceCropInsets = crop.isEffectivelyEmpty ? nil : crop
            }
        )
    }

    private func hexColorBinding(_ value: Binding<String>) -> Binding<Color> {
        Binding(
            get: { Color(hex: value.wrappedValue) },
            set: { color in value.wrappedValue = color.hexString ?? value.wrappedValue }
        )
    }
}

// MARK: - Chapters

private let chapterTint = StudioTheme.cyanTrack

extension EditorInspectorView {
    /// Chapters in timeline order.
    private var sortedChapters: [DemoChapter] {
        (project.chapters ?? []).sorted(by: ChapterMath.precedes)
    }

    private var selectedChapter: DemoChapter? {
        guard let selectedChapterID else { return nil }
        return project.chapters?.first { $0.id == selectedChapterID }
    }

    private func chapterNumber(_ id: UUID) -> Int {
        (sortedChapters.firstIndex { $0.id == id } ?? 0) + 1
    }

    @ViewBuilder
    private var chaptersInspector: some View {
        let chapters = sortedChapters
        InspectorSection("Chapters") {
            if chapters.isEmpty {
                HStack(spacing: 7) {
                    Image(systemName: "bookmark")
                    Text("No chapters")
                }
                .font(.system(size: 10))
                .foregroundStyle(StudioTheme.secondaryText)
                .help("Double-click the Chapters lane or add one here")
            } else {
                VStack(spacing: 4) {
                    ForEach(Array(chapters.enumerated()), id: \.element.id) { index, chapter in
                        chapterRow(chapter, number: index + 1)
                    }
                }
            }
            HStack(spacing: 8) {
                Button("Add chapter", action: addChapter)
                    .help("Add a 4-second chapter after the last one")
                    .accessibilityIdentifier("chapters.addChapter")
                Button("From zooms", action: deriveChaptersFromZooms)
                    .help("Create chapters from the zoom blocks")
                    .accessibilityIdentifier("chapters.fromZooms")
            }
            .font(.system(size: 10, weight: .medium))
            .controlSize(.small)
        }

        if let selected = selectedChapter {
            let chapter = chapterBinding(selected)
            InspectorSection(L10n.format("Chapter %lld", chapterNumber(selected.id))) {
                TextField("Title", text: chapter.title)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .accessibilityIdentifier("chapters.title")
                NumberField(
                    title: "Start",
                    value: chapterTimeBinding(chapter, value: \.start, edit: ChapterEdit.start),
                    range: 0...max(0, project.duration),
                    suffix: "s"
                )
                NumberField(
                    title: "End",
                    value: chapterTimeBinding(chapter, value: \.end, edit: ChapterEdit.end),
                    range: 0...max(0, project.duration),
                    suffix: "s"
                )
                Toggle("Enabled", isOn: chapter.isEnabled)
                    .font(.system(size: 11))
                Button(role: .destructive) {
                    removeChapter(selected.id)
                } label: {
                    Label("Remove", systemImage: "trash")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(StudioTheme.red)
            }
            .id(selected.id)
        }

        InspectorSection("AI") {
            TextField("What does this demo show?", text: productDescriptionBinding, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
                .accessibilityIdentifier("chapters.productDescription")
            HStack(spacing: 8) {
                Button("Generate chapters", action: generateChapters)
                    .help(LocalizedStringKey(textCompletion == nil
                        ? "Set up an AI model in Settings"
                        : "Write chapters from the clicks, zooms and typing"))
                    .accessibilityIdentifier("chapters.generate")
                if isGeneratingChapters {
                    ProgressView().controlSize(.small)
                }
            }
            .font(.system(size: 10, weight: .medium))
            .controlSize(.small)
            .disabled(textCompletion == nil || isGeneratingChapters)
            if let chapterError {
                Text(verbatim: chapterError)
                    .font(.system(size: 9))
                    .foregroundStyle(StudioTheme.red)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func chapterRow(_ chapter: DemoChapter, number: Int) -> some View {
        let isSelected = selectedChapterID == chapter.id
        return HStack(spacing: 7) {
            Text(verbatim: "\(number)")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(chapter.isEnabled ? chapterTint : Color.gray.opacity(0.5))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Group {
                    if chapter.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Untitled")
                    } else {
                        Text(verbatim: chapter.title)
                    }
                }
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                Text(verbatim: "\(seconds(chapter.start))–\(seconds(chapter.end))s")
                    .font(.system(size: 8, design: .monospaced))
                    .foregroundStyle(StudioTheme.secondaryText)
            }
            Spacer(minLength: 4)
            Toggle("Enabled", isOn: chapterBinding(chapter).isEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
        .padding(.horizontal, 7)
        .frame(height: 36)
        .background((isSelected ? StudioTheme.controlPressed : StudioTheme.inset))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(isSelected ? chapterTint.opacity(0.9) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { selectedChapterID = chapter.id }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Chapter \(number)"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("chapters.chapter.\(chapter.id.uuidString)")
    }

    private func seconds(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2)))
    }

    private func chapterBinding(_ chapter: DemoChapter) -> Binding<DemoChapter> {
        Binding(
            get: { project.chapters?.first { $0.id == chapter.id } ?? chapter },
            set: { updated in
                guard let index = project.chapters?.firstIndex(where: { $0.id == chapter.id }) else { return }
                project.chapters?[index] = updated
            }
        )
    }

    private func chapterTimeBinding(
        _ chapter: Binding<DemoChapter>,
        value: KeyPath<DemoChapter, Double>,
        edit: @escaping (Double) -> ChapterEdit
    ) -> Binding<Double> {
        Binding(
            get: { chapter.wrappedValue[keyPath: value] },
            set: { requested in
                chapter.wrappedValue = ChapterMath.applying(
                    edit(requested),
                    to: chapter.wrappedValue,
                    duration: project.duration
                )
            }
        )
    }

    private var productDescriptionBinding: Binding<String> {
        Binding(
            get: { project.settings.productDescription ?? "" },
            set: { project.settings.productDescription = $0.isEmpty ? nil : $0 }
        )
    }

    private func addChapter() {
        let existing = project.chapters ?? []
        guard let chapter = ChapterMath.newChapter(
            at: existing.map(\.end).max() ?? 0,
            duration: project.duration,
            title: L10n.format("Chapter %lld", existing.count + 1)
        ) else { return }
        project.chapters = existing + [chapter]
        selectedChapterID = chapter.id
    }

    private func removeChapter(_ id: UUID) {
        project.chapters?.removeAll { $0.id == id }
        if selectedChapterID == id { selectedChapterID = nil }
    }

    private func deriveChaptersFromZooms() {
        let derived = ChapterMath.chaptersFromZooms(project: project) { L10n.format("Chapter %lld", $0) }
        project.chapters = derived
        selectedChapterID = derived.first?.id
        chapterError = nil
    }

    private func generateChapters() {
        guard let provider = textCompletion, !isGeneratingChapters else { return }
        let snapshot = project
        let language = L10n.locale.identifier
        isGeneratingChapters = true
        chapterError = nil
        model.performEditorOperation {
            defer { isGeneratingChapters = false }
            do {
                let chapters = try await DemoChapterGenerator.generateChapters(
                    project: snapshot,
                    language: language,
                    provider: provider
                )
                project.chapters = chapters
                selectedChapterID = chapters.first?.id
            } catch {
                chapterError = L10n.tr(error.localizedDescription)
            }
        }
    }
}

private enum ContentCropPreset: String, CaseIterable, Identifiable {
    case fullWindow
    case chrome
    case safari
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullWindow: return "Full window"
        case .chrome: return "Chrome page"
        case .safari: return "Safari page"
        case .custom: return "Custom"
        }
    }

    func matches(_ crop: SourceCropInsets) -> Bool {
        let expected: SourceCropInsets
        switch self {
        case .chrome: expected = .chromeContent
        case .safari: expected = .safariContent
        case .fullWindow: expected = SourceCropInsets()
        case .custom: return false
        }
        let value = crop.sanitized
        let reference = expected.sanitized
        return abs(value.top - reference.top) < 0.000_001
            && abs(value.leading - reference.leading) < 0.000_001
            && abs(value.bottom - reference.bottom) < 0.000_001
            && abs(value.trailing - reference.trailing) < 0.000_001
    }
}

private struct WallpaperSwatch: View {
    let url: URL
    let isSelected: Bool
    @State private var thumbnail: CGImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(StudioTheme.inset)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .overlay {
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(StudioTheme.secondaryText)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(
                        isSelected ? StudioTheme.purple : StudioTheme.line,
                        lineWidth: isSelected ? 2 : 1
                    )
            }
            .overlay(alignment: .bottomTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                        .padding(4)
                }
            }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .task(id: url) {
                let decoded = await WallpaperThumbnails.shared.thumbnail(at: url)
                if !Task.isCancelled { thumbnail = decoded }
            }
    }
}

/// Decode only the small swatches, off the UI thread. Opening the inspector
/// again or scrolling back through the system gallery reuses its thumbnails.
private actor WallpaperThumbnails {
    static let shared = WallpaperThumbnails()
    private let images = NSCache<NSURL, CGImage>()

    private init() { images.countLimit = 48 }

    func thumbnail(at url: URL) -> CGImage? {
        if let cached = images.object(forKey: url as NSURL) { return cached }
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 240,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source,
            0,
            options as CFDictionary
        ) else { return nil }
        images.setObject(image, forKey: url as NSURL)
        return image
    }
}

/// The gallery draws the same artwork the renderer uses, so a swatch can never
/// promise a pointer the export will not produce.
private struct CursorStyleSwatch: View {
    let appearance: CursorAppearance
    let tintHex: String
    let isSelected: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(white: 0.9), Color(white: 0.17)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            if let image = CursorSwatchCache.image(for: appearance, tintHex: tintHex) {
                Image(decorative: image, scale: 2)
                    .interpolation(.high)
            }
        }
        .frame(height: 40)
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(
                    isSelected ? StudioTheme.purple : StudioTheme.line,
                    lineWidth: isSelected ? 2 : 1
                )
        }
        .overlay(alignment: .bottomTrailing) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .padding(3)
            }
        }
    }
}

/// Swatches are bitmaps; redrawing them on every inspector layout pass would
/// rasterize six cursors per keystroke elsewhere in the panel.
@MainActor
private enum CursorSwatchCache {
    private static var images: [String: CGImage] = [:]

    static func image(for appearance: CursorAppearance, tintHex: String) -> CGImage? {
        let key = appearance.rawValue + (appearance.usesAccentTint ? "-\(tintHex)" : "")
        if let cached = images[key] { return cached }
        let tint = NSColor(Color(hex: tintHex))
        guard let made = CursorArtwork.preview(
            for: appearance,
            tint: tint,
            size: CGSize(width: 54, height: 66)
        ) else { return nil }
        images[key] = made
        return made
    }
}

private struct BackgroundPresetSwatch: View {
    let preset: BackgroundPreset
    let isSelected: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [Color(hex: preset.primaryHex), Color(hex: preset.secondaryHex)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .frame(height: 34)
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(
                        isSelected ? StudioTheme.purple : StudioTheme.line,
                        lineWidth: isSelected ? 2 : 1
                    )
            }
            .overlay(alignment: .bottomTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                        .padding(4)
                }
            }
    }
}

private struct InspectorDisclosureSection<Content: View>: View {
    let title: String
    let detail: String?
    @Binding var isExpanded: Bool
    @ViewBuilder let content: Content

    init(_ title: String, detail: String? = nil, isExpanded: Binding<Bool>,
         @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        self._isExpanded = isExpanded
        self.content = content()
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 11) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
        } label: {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(title))
                    .font(.system(size: 10, weight: .semibold))
                Spacer()
                if let detail {
                    Text(detail)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(StudioTheme.secondaryText)
                }
            }
        }
        .tint(StudioTheme.secondaryText)
        .padding(13)
        .background(StudioTheme.inset)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(StudioTheme.line, lineWidth: 1)
        )
    }
}

private struct InspectorSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(LocalizedStringKey(title))
                .textCase(.uppercase)
                .font(.system(size: 9, weight: .bold))
                .tracking(0.7)
                .foregroundStyle(StudioTheme.secondaryText)
            content
        }
        .padding(13)
        .background(StudioTheme.inset)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(StudioTheme.line, lineWidth: 1)
        )
    }
}

private struct LabeledSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var label: String = "Amount"
    var suffix: String = ""
    var multiplier = 1.0
    var decimals = 1

    private var displayValue: String {
        (value * multiplier).formatted(.number.precision(.fractionLength(decimals))) + suffix
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(LocalizedStringKey(label))
                Spacer()
                Text(verbatim: displayValue)
                    .fontDesign(.monospaced)
                    .foregroundStyle(StudioTheme.secondaryText)
            }
            .font(.system(size: 10))
            Slider(value: $value, in: range)
                .controlSize(.small)
                .accessibilityLabel(Text(LocalizedStringKey(label)))
                .accessibilityValue(Text(verbatim: displayValue))
        }
    }
}

private struct NumberField: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let suffix: String
    var sliderLimit: Double? = nil
    @State private var dragLimit: Double?
    @State private var draft = ""
    @State private var originalDraft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack {
            Text(LocalizedStringKey(title)).font(.system(size: sliderLimit == nil ? 10 : 11))
                .frame(width: sliderLimit == nil ? nil : 54, alignment: .leading)
            if let sliderLimit {
                // Keep the scale fixed during a drag, including long holds
                // entered via the numeric field beyond the usual range.
                let upper = max(sliderLimit, value)
                Slider(value: $value, in: 0...(dragLimit ?? upper), onEditingChanged: { editing in
                    dragLimit = editing ? upper : nil
                })
                    .accessibilityLabel(Text(LocalizedStringKey(title)))
                    .controlSize(.small)
            } else { Spacer() }
            TextField(LocalizedStringKey(title), text: $draft)
                .textFieldStyle(.roundedBorder)
                .frame(width: sliderLimit == nil ? 76 : 54)
                .focused($isFocused)
                .accessibilityLabel(Text(LocalizedStringKey(title)))
                .onSubmit { commit() }
                .onAppear { refresh() }
                .onChange(of: isFocused) { _, focused in
                    if !focused { commit() }
                }
                .onChange(of: value) { _, newValue in
                    if !isFocused { refresh() }
                }
            Text(suffix)
                .font(.system(size: 9))
                .foregroundStyle(StudioTheme.secondaryText)
        }
    }

    private func refresh() {
        draft = value.formatted(.number.precision(.fractionLength(2)).grouping(.never))
        originalDraft = draft
    }

    private func commit() {
        // Merely focusing a rounded display must not rewrite its full-precision
        // value or silently turn an automatic cue into a manual override.
        guard draft != originalDraft else { return }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = .current
        let number = Double(draft.trimmingCharacters(in: .whitespaces))
            ?? formatter.number(from: draft)?.doubleValue
        if let number, number.isFinite {
            let bounded = number.clamped(to: range)
            if abs(bounded - value) > 0.000_000_001 { value = bounded }
        }
        refresh()
    }
}

private extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var number: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&number)
        let red, green, blue: Double
        if cleaned.count == 6 {
            red = Double((number >> 16) & 0xff) / 255
            green = Double((number >> 8) & 0xff) / 255
            blue = Double(number & 0xff) / 255
        } else {
            red = 0.42; green = 0.36; blue = 0.96
        }
        self.init(red: red, green: green, blue: blue)
    }

    var hexString: String? {
        guard let color = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        return String(
            format: "#%02X%02X%02X",
            Int(color.redComponent * 255),
            Int(color.greenComponent * 255),
            Int(color.blueComponent * 255)
        )
    }
}
