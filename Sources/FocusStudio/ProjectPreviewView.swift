import AVFoundation
import AVKit
import FocusStudioAutomation
import FocusStudioCore
import SwiftUI

/// Finish the frame being decoded, then chase only the newest position.
/// Cancelling on every pointer event starves reverse seeks on long GOPs.
@MainActor
final class PreviewSeekQueue {
    typealias Decode = (Double, @escaping @MainActor @Sendable (Bool) -> Void) -> Void
    private let timeout: Duration
    private var active: UUID?
    private var pending: Double?
    private var watchdog: Task<Void, Never>?
    var isSeeking: Bool { active != nil }

    init(timeout: Duration = .seconds(2)) { self.timeout = timeout }

    func reset() {
        active = nil
        pending = nil
        watchdog?.cancel()
        watchdog = nil
    }

    func submit(_ seconds: Double, retry: Bool = true, decode: @escaping Decode,
                cancel: @escaping () -> Void, settled: @escaping (Bool) -> Void) {
        guard active == nil else { pending = seconds; return }
        let id = UUID()
        active = id
        let complete: @MainActor @Sendable (Bool) -> Void = { [weak self] finished in
            guard let self, self.active == id else { return }
            let latest = self.pending
            self.reset()
            if let latest, latest != seconds {
                self.submit(latest, decode: decode, cancel: cancel, settled: settled)
            } else if !finished && retry {
                self.submit(seconds, retry: false, decode: decode, cancel: cancel, settled: settled)
            } else {
                settled(finished)
            }
        }
        watchdog = Task { [timeout] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard !Task.isCancelled else { return }
            cancel()
            complete(false)
        }
        decode(seconds, complete)
    }
}

struct ProjectPreviewView: View {
    let project: RecordingProject
    let playbackClock: EditorPlaybackClock
    @Binding var isPlaying: Bool
    var seekRevision: Int
    @Binding var renderError: String?
    @State private var seeks = PreviewSeekQueue()

    @State private var player = AVPlayer()
    @State private var isLoading = true
    @State private var observerToken: Any?
    @State private var isVisible = false
    @State private var renderGeneration = UUID()
    @State private var playbackDuration = 0.0

    var body: some View {
        let _ = EditorPlaybackMetrics.record("preview.body")
        ZStack {
            Color.black.opacity(0.35)
            PlayerView(player: player)

            if isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Rendering preview…")
                        .font(.system(size: 11, weight: .medium))
                }
                .padding(10)
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: player.currentItem == nil ? .center : .topTrailing)
                .padding(12)
            }

            if let renderError {
                VStack(spacing: 9) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 24))
                    Text(renderError)
                        .font(.system(size: 11))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }
                .padding(18)
                .background(.ultraThinMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .aspectRatio(previewRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: project.settings.hasDecorativeBackground ? 9 : 0, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: project.settings.hasDecorativeBackground ? 9 : 0, style: .continuous)
                .stroke(Color.white.opacity(0.09), lineWidth: 1)
        )
        // A name change or a media-library import does not alter visible
        // frames. Rebuilding the AV composition for either makes the editor
        // appear to pause while the person is still arranging their project.
        .task(id: renderKey) {
            let generation = UUID()
            renderGeneration = generation
            // Keep the user's play intent, but never play stale audio while
            // rebuilding or waiting for the inspector debounce to settle.
            player.pause()
            cancelSeeks()
            isLoading = true
            renderError = nil
            do {
                // Inspector sliders can emit dozens of values per second. A short
                // debounce keeps preview changes fluid instead of rebuilding an
                // AVVideoComposition for every intermediate drag position.
                try await Task.sleep(for: .milliseconds(120))
                try Task.checkCancellation()
                let item = try await ProjectVideoRenderer.makePlayerItem(project: project)
                guard !Task.isCancelled, isVisible, renderGeneration == generation else { return }
                player.replaceCurrentItem(with: item)
                // Scrubs during preparation have already updated the clock.
                seekToClock()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isVisible, renderGeneration == generation else { return }
                player.replaceCurrentItem(with: nil)
                isPlaying = false
                renderError = error.localizedDescription
                isLoading = false
                reconcilePlayback()
            }
        }
        .onAppear {
            isVisible = true
            playbackDuration = project.duration
            installTimeObserver()
        }
        .onChange(of: project.duration) { _, duration in
            // The long-lived observer must use the edited output duration,
            // rather than the project value captured when the editor opened.
            playbackDuration = duration
        }
        .onDisappear {
            isVisible = false
            renderGeneration = UUID()
            cancelSeeks()
            player.pause()
            removeTimeObserver()
            player.replaceCurrentItem(with: nil)
        }
        .onChange(of: isPlaying) { _, _ in
            reconcilePlayback()
        }
        .onChange(of: seekRevision) { _, _ in
            guard isVisible, player.currentItem != nil, !isLoading || seeks.isSeeking else { return }
            seekToClock()
        }
    }

    private func cancelSeeks() {
        guard seeks.isSeeking else { return }
        seeks.reset()
        player.currentItem?.cancelPendingSeeks()
    }

    private func seekToClock() {
        if !seeks.isSeeking { player.pause() }
        // Rebuilds and scrubs share one queue and exact output-frame precision.
        seeks.submit(playbackClock.takeSeekTarget(), decode: { [player] seconds, complete in
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 60_000),
                        toleranceBefore: .zero, toleranceAfter: .zero) { finished in
                Task { @MainActor in complete(finished) }
            }
        }, cancel: { [player] in player.currentItem?.cancelPendingSeeks() }) { finished in
            isLoading = false
            if finished {
                renderError = nil
            } else if !playbackClock.hasPendingSeek {
                isPlaying = false
                playbackClock.update(player.currentTime().seconds.clamped(to: 0...max(playbackDuration, 0.001)))
                renderError = (player.currentItem?.error ?? player.error)?.localizedDescription
                    ?? L10n.tr("Frame unavailable. Seek again to retry.")
            }
            reconcilePlayback()
        }
    }

    private func reconcilePlayback() {
        guard isVisible else { return }
        // Seeking after reaching the end can reset AVPlayer's rate to zero.
        // Apply the latest intent only after the last exact seek completes;
        // an earlier Play must never override a newer Pause while decoding.
        if isPlaying, player.currentItem != nil, !isLoading, !seeks.isSeeking, !playbackClock.hasPendingSeek { player.play() }
        else { player.pause() }
    }

    private var previewRatio: CGFloat {
        if let ratio = project.settings.resolvedCanvasAspectRatio.ratio {
            return CGFloat(ratio)
        }
        let sourceSize = CGSize(
            width: max(1, project.sourceWidth),
            height: max(1, project.sourceHeight)
        )
        let crop = project.settings.sourceCropInsets?.sourceRect(in: sourceSize)
            ?? CGRect(origin: .zero, size: sourceSize)
        return crop.width / max(1, crop.height)
    }

    private var renderKey: RenderKey {
        let referencedIDs = Set((project.videoClips ?? []).compactMap(\.mediaAssetID))
        return RenderKey(
            id: project.id,
            sourceVideoPath: project.sourceVideoPath,
            duration: project.duration,
            sourceWidth: project.sourceWidth,
            sourceHeight: project.sourceHeight,
            videoClips: project.videoClips,
            videoTransitions: project.videoTransitions,
            mediaAssets: project.mediaAssets?.filter { referencedIDs.contains($0.id) } ?? [],
            editCutTimes: project.editCutTimes,
            zoomSegments: project.zoomSegments,
            regionEffects: project.regionEffects,
            settings: project.settings
        )
    }

    private func installTimeObserver() {
        guard observerToken == nil else { return }
        observerToken = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30),
            queue: .main
        ) { time in
            MainActor.assumeIsolated {
                guard isVisible, isPlaying, !seeks.isSeeking, !isLoading, !playbackClock.hasPendingSeek else { return }
                let seconds = time.seconds
                guard seconds.isFinite else { return }
                playbackClock.update(seconds.clamped(to: 0...max(playbackDuration, 0.001)))
                if seconds >= playbackDuration - 0.02 {
                    isPlaying = false
                }
            }
        }
    }

    private func removeTimeObserver() {
        if let observerToken {
            player.removeTimeObserver(observerToken)
            self.observerToken = nil
        }
    }
}

private struct RenderKey: Hashable {
    let id: UUID
    let sourceVideoPath: String
    let duration: Double
    let sourceWidth: Int
    let sourceHeight: Int
    let videoClips: [DemoVideoClip]?
    let videoTransitions: [DemoVideoTransition]?
    let mediaAssets: [DemoMediaAsset]
    let editCutTimes: [Double]?
    let zoomSegments: [ZoomSegment]
    let regionEffects: [RegionEffect]?
    let settings: ProjectSettings
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}
