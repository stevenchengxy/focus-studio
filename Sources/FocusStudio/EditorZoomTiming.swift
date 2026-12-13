import FocusStudioCore
import SwiftUI

enum ZoomPace: String, CaseIterable {
    case fast = "Fast"
    case natural = "Natural"
    case gentle = "Gentle"

    private var phases: (incoming: Double, outgoing: Double) {
        switch self {
        case .fast: return (0.18, 0.22)
        case .natural: return (ProjectSettings.defaultZoomEaseIn, ProjectSettings.defaultZoomEaseOut)
        case .gentle: return (ProjectSettings.defaultZoomEaseIn * 1.35, ProjectSettings.defaultZoomEaseOut * 1.35)
        }
    }

    func apply(to zoom: ZoomSegment, in project: RecordingProject) -> ZoomSegment {
        ZoomTiming.applying(.pacing(easeIn: phases.incoming, hold: nil, easeOut: phases.outgoing),
                            to: zoom, projectDuration: TimelineMath.zoomTimingLimit(for: zoom, in: project),
                            settings: project.settings)
    }

    func matches(_ timing: ResolvedZoomTiming) -> Bool {
        abs(timing.easeIn - phases.incoming) < 0.005 && abs(timing.easeOut - phases.outgoing) < 0.005
    }
}

/// One selected cue, in presentation time. Only the small playhead observes
/// the playback clock. Scrubbing changes the transport, never the cue.
struct ZoomTimingGraph: View {
    let timing: ResolvedZoomTiming
    let style: ScreenAnimationStyle
    let clock: EditorPlaybackClock
    @Binding var currentTime: Double

    static func time(at fraction: Double, in timing: ResolvedZoomTiming) -> Double {
        timing.start + min(1, max(0, fraction)) * max(0, timing.duration)
    }

    var body: some View {
        let duration = max(0.000_001, timing.duration)
        GeometryReader { geometry in
            let width = geometry.size.width
            Canvas { context, size in
                let baseline = size.height - 5
                var path = Path()
                for i in 0...96 {
                    let fraction = Double(i) / 96
                    let time = duration * fraction
                    let entering = timing.easeIn > 0 ? TimelineMath.transitionAmount(time / timing.easeIn, style: style, isEntering: true) : 1
                    let leaving = timing.easeOut > 0 ? TimelineMath.transitionAmount((duration - time) / timing.easeOut, style: style, isEntering: false) : 1
                    let point = CGPoint(x: fraction * size.width, y: baseline - min(entering, leaving) * (baseline - 6))
                    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
                var fill = path
                fill.addLine(to: CGPoint(x: size.width, y: baseline))
                fill.addLine(to: CGPoint(x: 0, y: baseline))
                fill.closeSubpath()
                let accent = StudioTheme.purple
                context.fill(fill, with: .linearGradient(Gradient(colors: [accent.opacity(0.30), accent.opacity(0.025)]),
                                                         startPoint: .zero, endPoint: CGPoint(x: 0, y: baseline)))
                for boundary in [timing.easeIn, duration - timing.easeOut] where boundary > 0 && boundary < duration {
                    let x = size.width * boundary / duration
                    var tick = Path()
                    tick.move(to: CGPoint(x: x, y: 6))
                    tick.addLine(to: CGPoint(x: x, y: baseline))
                    context.stroke(tick, with: .color(accent.opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                }
                context.stroke(path, with: .color(accent), lineWidth: 2)
            }
            .overlay(alignment: .leading) {
                EditorPlaybackTimeReader(clock: clock) { time in
                    if time >= timing.start && time <= timing.end {
                        Capsule().fill(StudioTheme.text)
                            .frame(width: 2)
                            .offset(x: max(0, width - 2) * (time - timing.start) / duration)
                    }
                }
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                currentTime = Self.time(at: event.location.x / max(1, width), in: timing)
            })
        }
        .frame(height: 44)
        .help("Drag to preview this zoom.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Preview zoom"))
        .accessibilityIdentifier("editor.zoomTimingGraph")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 0.05 : -0.05
            let fraction = min(1, max(0, (clock.time - timing.start) / duration))
            currentTime = Self.time(at: fraction + step, in: timing)
        }
    }
}
