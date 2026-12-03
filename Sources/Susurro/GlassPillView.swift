import AppKit
import SwiftUI

struct GlassPillView: View {
    let display: PillDisplay
    let level: PillLevel
    let rhythm: PillRhythm
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            glassLayer
            contentLayer
        }
        .panelSized()
    }

    private var glassLayer: some View {
        GlassEffectContainer(spacing: PillLayout.dropGap) {
            ZStack {
                if let geometry {
                    if let drop = geometry.drop {
                        Color.clear.liquidGlass(.circle, id: "drop", at: drop, in: glass, leaving: leavingDrop)
                    }
                    Color.clear.liquidGlass(.capsule, id: "voice", at: geometry.voice, in: glass, leaving: leavingVoice)
                }
            }
            .panelSized()
        }
    }

    private var contentLayer: some View {
        ZStack {
            if let state = display.state, let geometry {
                if let drop = geometry.drop {
                    StatusDrop(isLocked: state == .handsFree, sign: geometry.sign, drop: drop, rhythm: pace)
                        .placed(at: drop, within: PillLayout.panel)
                        .transition(contentTransition)
                }
                VoiceCapsule(state: state, geometry: geometry, level: level, display: display, rhythm: pace)
                    .placed(at: geometry.voice, within: PillLayout.panel)
                    .transition(contentTransition)
            }
        }
        .panelSized()
        .foregroundStyle(ink)
        .environment(\.pillContentTransition, contentTransition)
    }

    private var geometry: PillGeometry? {
        display.state.map { PillLayout.geometry(of: $0, measuring: PillReason.width(of:)) }
    }

    private var ink: Color {
        colorScheme == .dark ? .white : .black
    }

    private var pace: PillRhythm {
        reduceMotion ? .frozen : rhythm
    }

    private var contentTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.85))
    }

    private var leavingDrop: GlassEffectTransition {
        reduceMotion ? .identity : .matchedGeometry
    }

    private var leavingVoice: GlassEffectTransition {
        reduceMotion ? .identity : .materialize
    }
}

private struct StatusDrop: View {
    let isLocked: Bool
    let sign: CGRect?
    let drop: CGRect
    let rhythm: PillRhythm
    @Environment(\.pillContentTransition) private var swap

    var body: some View {
        ZStack {
            if let sign {
                if isLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.red)
                        .placed(at: sign, within: drop)
                        .transition(swap)
                } else {
                    RecordingDot(rhythm: rhythm)
                        .placed(at: sign, within: drop)
                        .transition(swap)
                }
            }
        }
    }
}

private struct RecordingDot: View {
    let rhythm: PillRhythm

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: rhythm.isFrozen)) { timeline in
            Circle()
                .fill(.red)
                .opacity(rhythm.pulse(at: timeline.date))
        }
    }
}

private struct VoiceCapsule: View {
    let state: PillState
    let geometry: PillGeometry
    let level: PillLevel
    let display: PillDisplay
    let rhythm: PillRhythm
    @Environment(\.pillContentTransition) private var swap

    var body: some View {
        ZStack {
            switch state {
            case .holding, .handsFree:
                Waveform(bars: geometry.bars, voice: geometry.voice, level: level, isFlat: display.isFlattened, rhythm: rhythm)
                    .transition(swap)
            case .processing:
                ProcessingDots(dots: geometry.dots, voice: geometry.voice, rhythm: rhythm)
                    .transition(swap)
            case .failed(let reason):
                FailureNote(reason: reason, geometry: geometry)
                    .transition(swap)
            }
        }
    }
}

private struct Waveform: View {
    let bars: [CGRect]
    let voice: CGRect
    let level: PillLevel
    let isFlat: Bool
    let rhythm: PillRhythm

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
            let loudness = level.loudness(at: timeline.date)
            ZStack {
                ForEach(0..<PillLayout.barCount, id: \.self) { bar in
                    Capsule()
                        .placed(at: frame(of: bar, at: timeline.date, loudness: loudness), within: voice)
                }
            }
        }
    }

    private func frame(of bar: Int, at date: Date, loudness: CGFloat) -> CGRect {
        let slot = bars[bar]
        return slot.insetBy(dx: 0, dy: (slot.height - height(of: bar, at: date, loudness: loudness)) / 2)
    }

    private func height(of bar: Int, at date: Date, loudness: CGFloat) -> CGFloat {
        isFlat ? PillLayout.flatBarHeight : PillLayout.barHeight(loudness: loudness, sway: rhythm.sway(ofBar: bar, at: date))
    }
}

private struct ProcessingDots: View {
    private static let liftHeight: CGFloat = 2
    let dots: [CGRect]
    let voice: CGRect
    let rhythm: PillRhythm

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: rhythm.isFrozen)) { timeline in
            ZStack {
                ForEach(0..<PillLayout.dotCount, id: \.self) { dot in
                    Circle()
                        .placed(at: dots[dot], within: voice)
                        .offset(y: -Self.liftHeight * rhythm.lift(ofDot: dot, at: timeline.date))
                }
            }
        }
    }
}

private struct FailureNote: View {
    let reason: String
    let geometry: PillGeometry

    var body: some View {
        ZStack {
            if let warning = geometry.sign {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.orange)
                    .placed(at: warning, within: geometry.voice)
            }
            if let slot = geometry.reason {
                Text(reason)
                    .font(Font(PillReason.font))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .placed(at: slot, within: geometry.voice)
            }
        }
    }
}

enum PillReason {
    static let font = NSFont.systemFont(ofSize: 13, weight: .medium)

    static func width(of reason: String) -> CGFloat {
        NSAttributedString(string: reason, attributes: [.font: font]).size().width
    }
}

private extension EnvironmentValues {
    @Entry var pillContentTransition: AnyTransition = .opacity
}

private extension View {
    func panelSized() -> some View {
        frame(width: PillLayout.panel.width, height: PillLayout.panel.height)
    }

    func placed(at slot: CGRect, within container: CGRect) -> some View {
        frame(width: slot.width, height: slot.height)
            .position(x: slot.midX - container.minX, y: slot.midY - container.minY)
    }

    func liquidGlass(_ shape: some Shape, id: String, at frame: CGRect, in namespace: Namespace.ID,
                     leaving transition: GlassEffectTransition) -> some View {
        self.frame(width: frame.width, height: frame.height)
            .glassEffect(.regular, in: shape)
            .glassEffectID(id, in: namespace)
            .glassEffectTransition(transition)
            .position(x: frame.midX, y: frame.midY)
    }
}
