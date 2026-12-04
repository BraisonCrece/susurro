import AppKit
import SwiftUI

struct GlassPillView: View {
    let display: PillDisplay
    let level: PillLevel
    let rhythm: PillRhythm
    @Namespace private var glassIDs
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            glassLayer
            inkLayer
        }
        .panelSized()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(display.scene?.state.accessibilityLabel ?? "")
        .accessibilityHidden(display.scene == nil)
    }

    private var glassLayer: some View {
        GlassEffectContainer(spacing: PillLayout.dropGap) {
            ZStack {
                if let pose {
                    glass("drop", at: pose.drop)
                    glass("voice", at: pose.voice)
                }
            }
            .panelSized()
        }
    }

    private var inkLayer: some View {
        ZStack {
            if let pose {
                PillInks(pose: pose, level: level, rhythm: pace, waveStart: display.waveStart)
                    .mask { GlassOutline(pose: pose) }
                    .id(identity)
                    .transition(.opacity)
            }
        }
        .panelSized()
        .foregroundStyle(ink)
    }

    private func glass(_ part: String, at frame: CGRect) -> some View {
        let id = "\(identity)-\(part)"
        return Color.clear.liquidGlass(id: id, at: frame, in: glassIDs).id(id)
    }

    private var pose: PillPose? {
        display.scene.map(PillLayout(scale: displayScale, measuring: PillReason.width(of:)).pose(of:))
    }

    private var identity: String {
        guard display.reducesMotion, let state = display.scene?.state else { return "pill" }
        return state.isListening ? "listening" : "\(state)"
    }

    private var ink: Color {
        colorScheme == .dark ? .white : .black
    }

    private var pace: PillRhythm {
        display.reducesMotion ? .frozen : rhythm
    }
}

enum PillGlass {
    /// One shape for every glass, so the capsule can morph into the answer card. Every pill
    /// glass is under twice this radius tall, so its corners round into a capsule's exact path.
    static let shape = RoundedRectangle(cornerRadius: 20)
}

private struct GlassOutline: View {
    let pose: PillPose

    var body: some View {
        ZStack {
            PillGlass.shape.placed(at: pose.drop)
            PillGlass.shape.placed(at: pose.voice)
        }
        .panelSized()
    }
}

private struct PillInks: View {
    let pose: PillPose
    let level: PillLevel
    let rhythm: PillRhythm
    let waveStart: Date

    var body: some View {
        ZStack {
            RecordingDot(rhythm: rhythm)
                .placed(at: pose.recordingDot.frame)
                .presence(pose.recordingDot.opacity)
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.blue)
                .placed(at: pose.commandSign.frame, sized: PillLayout.commandSize)
                .presence(pose.commandSign.opacity)
            Image(systemName: "lock.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(pose.isCommand ? .blue : .red)
                .placed(at: pose.lock.frame, sized: PillLayout.lockSize)
                .presence(pose.lock.opacity)
            VoiceMarks(marks: pose.marks, level: level, rhythm: rhythm, waveStart: waveStart)
                .inkShadow()
            if let failure = pose.failure {
                FailureNote(failure: failure)
                    .transition(.opacity)
            }
        }
        .panelSized()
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

private struct VoiceMarks: View {
    let marks: [PillMark]
    let level: PillLevel
    let rhythm: PillRhythm
    let waveStart: Date

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
            let loudness = level.loudness(at: timeline.date)
            ZStack {
                ForEach(0..<PillLayout.barCount, id: \.self) { index in
                    VoiceMark(mark: marks[index],
                              voiceShare: voiceShare(ofBar: index, loudness: loudness, at: timeline.date),
                              lift: rhythm.lift(ofDot: PillLayout.dot(ofMark: index), at: timeline.date, since: waveStart))
                        .presence(marks[index].opacity)
                }
            }
            .panelSized()
        }
    }

    private func voiceShare(ofBar bar: Int, loudness: CGFloat, at date: Date) -> CGFloat {
        PillLayout.barHeight(loudness: loudness, sway: rhythm.sway(ofBar: bar, at: date)) / PillLayout.tallestBar
    }
}

private struct VoiceMark: View, Animatable {
    var frame: CGRect
    var hearing: CGFloat
    var wave: CGFloat
    let voiceShare: CGFloat
    let lift: CGFloat

    init(mark: PillMark, voiceShare: CGFloat, lift: CGFloat) {
        frame = mark.frame
        hearing = mark.hearing
        wave = mark.wave
        self.voiceShare = voiceShare
        self.lift = lift
    }

    var animatableData: AnimatablePair<CGRect.AnimatableData, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(frame.animatableData, AnimatablePair(hearing, wave)) }
        set {
            frame.animatableData = newValue.first
            hearing = newValue.second.first
            wave = newValue.second.second
        }
    }

    var body: some View {
        Capsule()
            .frame(width: frame.width, height: frame.height * (1 - hearing * (1 - voiceShare)))
            .position(x: frame.midX, y: frame.midY - wave * lift)
    }
}

private struct FailureNote: View {
    let failure: PillFailure

    var body: some View {
        ZStack {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.orange)
                .placed(at: failure.warning.frame, sized: PillLayout.warningSize)
                .presence(failure.warning.opacity)
            Text(failure.reason)
                .font(Font(PillReason.font))
                .lineLimit(1)
                .truncationMode(.tail)
                .inkShadow()
                .placed(at: failure.text.frame, sized: failure.textSize)
                .presence(failure.text.opacity)
        }
        .panelSized()
    }
}

enum PillReason {
    static let font = NSFont.systemFont(ofSize: 13, weight: .medium)

    static func width(of reason: String) -> CGFloat {
        NSAttributedString(string: reason, attributes: [.font: font]).size().width
    }
}

private struct Presence: ViewModifier, Animatable {
    var level: Double

    var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(level * level)
    }
}

private extension View {
    func presence(_ level: Double) -> some View {
        modifier(Presence(level: level))
    }

    func panelSized() -> some View {
        frame(width: PillLayout.panel.width, height: PillLayout.panel.height)
    }

    func placed(at slot: CGRect) -> some View {
        frame(width: slot.width, height: slot.height)
            .position(x: slot.midX, y: slot.midY)
    }

    func placed(at slot: CGRect, sized natural: CGSize) -> some View {
        frame(width: natural.width, height: natural.height)
            .scaleEffect(slot.height / natural.height)
            .position(x: slot.midX, y: slot.midY)
    }

    func inkShadow() -> some View {
        shadow(color: .black.opacity(0.3), radius: 0.75, y: 0.5)
    }

    func liquidGlass(id: String, at frame: CGRect, in namespace: Namespace.ID) -> some View {
        self.frame(width: frame.width, height: frame.height)
            .glassEffect(.regular, in: PillGlass.shape)
            .glassEffectID(id, in: namespace)
            .glassEffectTransition(.materialize)
            .position(x: frame.midX, y: frame.midY)
    }
}
