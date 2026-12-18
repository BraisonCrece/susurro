import AppKit
import SwiftUI

/// How a pronunciation's text lays out in the card: one large line for a word or a short
/// phrase, wrapped lines for a sentence, and the language and meaning under it.
enum PronunciationText {
    static let wordFont = NSFont.systemFont(ofSize: 26, weight: .semibold)
    static let sentenceFont = NSFont.systemFont(ofSize: 16, weight: .medium)
    static let meaningFont = NSFont.systemFont(ofSize: 13)
    static let languageFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    static let wordLine: CGFloat = 32
    static let sentenceLine: CGFloat = 22
    static let meaningLine: CGFloat = 18
    static let textGap: CGFloat = 4
    static let meaningGap: CGFloat = 3
    static let languagePadding: CGFloat = 6
    static let languageGap: CGFloat = 6
    private static let sentenceLines = 6
    private static let meaningLines = 4

    struct Layout: Equatable {
        let isSentence: Bool
        let textLines: Int
        let meaningLines: Int
        let width: CGFloat

        var textHeight: CGFloat { CGFloat(textLines) * (isSentence ? sentenceLine : wordLine) }
        var meaningHeight: CGFloat { CGFloat(meaningLines) * meaningLine }
        var height: CGFloat { textGap + textHeight + meaningGap + meaningHeight }
    }

    static func size(of pronunciation: Pronunciation, width: CGFloat) -> CGSize {
        let layout = layout(of: pronunciation, width: width)
        return CGSize(width: layout.width, height: layout.height)
    }

    static func layout(of pronunciation: Pronunciation, width: CGFloat) -> Layout {
        let language = languageWidth(of: pronunciation.language)
        let meaningColumn = max(1, width - language - languageGap)
        let meaning = min(lines(of: pronunciation.meaning, in: meaningFont, width: meaningColumn), meaningLines)
        guard !isSentence(pronunciation, width: width) else {
            return Layout(isSentence: true,
                          textLines: min(lines(of: pronunciation.text, in: sentenceFont, width: width), sentenceLines),
                          meaningLines: meaning, width: width)
        }
        let natural = max(self.width(of: pronunciation.text, in: wordFont),
                          language + languageGap + self.width(of: pronunciation.meaning, in: meaningFont))
        return Layout(isSentence: false, textLines: 1, meaningLines: meaning, width: min(natural, width))
    }

    static func isSentence(_ pronunciation: Pronunciation, width: CGFloat) -> Bool {
        self.width(of: pronunciation.text, in: wordFont) > width
    }

    static func width(of text: String, in font: NSFont) -> CGFloat {
        NSAttributedString(string: text, attributes: [.font: font]).size().width.rounded(.up)
    }

    static func languageName(of language: String) -> String {
        let spanish = Locale(identifier: "es")
        let code = Locale(identifier: language).language.languageCode?.identifier ?? language
        return spanish.localizedString(forLanguageCode: code)?.capitalized(with: spanish) ?? language
    }

    static func languageWidth(of language: String) -> CGFloat {
        width(of: languageName(of: language), in: languageFont) + 2 * languagePadding
    }

    static func lineSpacing(of font: NSFont, in line: CGFloat) -> CGFloat {
        max(0, line - NSLayoutManager().defaultLineHeight(for: font))
    }

    private static func lines(of text: String, in font: NSFont, width: CGFloat) -> Int {
        guard !text.isEmpty else { return 1 }
        let storage = NSTextStorage(string: text, attributes: [.font: font])
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var lines = 0
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, _, _ in lines += 1 }
        return max(lines, 1)
    }
}

struct PronunciationBody: View {
    let pronunciation: Pronunciation
    let voice: PillVoice
    let columnWidth: CGFloat
    let reducesMotion: Bool
    let actions: PillCardActions
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let layout = PronunciationText.layout(of: pronunciation, width: columnWidth)
        VStack(alignment: .leading, spacing: 0) {
            spokenText(layout)
                .padding(.top, PronunciationText.textGap)
            meaning(layout)
                .padding(.top, PronunciationText.meaningGap)
            Spacer(minLength: PillLayout.playerGap)
            if case .failed(let reason) = voice {
                VoiceFailure(reason: reason, retry: actions.retry)
            } else {
                VoicePlayer(voice: voice, pace: pronunciation.pace, reducesMotion: reducesMotion, actions: actions)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
    }

    private func spokenText(_ layout: PronunciationText.Layout) -> some View {
        let font = layout.isSentence ? PronunciationText.sentenceFont : PronunciationText.wordFont
        let line = layout.isSentence ? PronunciationText.sentenceLine : PronunciationText.wordLine
        return Text(spoken)
            .font(Font(font))
            .lineSpacing(PronunciationText.lineSpacing(of: font, in: line))
            .lineLimit(layout.textLines)
            .truncationMode(.tail)
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: layout.textHeight, alignment: layout.isSentence ? .topLeading : .leading)
            .textSelection(.enabled)
            .cardInkShadow()
    }

    private func meaning(_ layout: PronunciationText.Layout) -> some View {
        HStack(alignment: .top, spacing: PronunciationText.languageGap) {
            Text(PronunciationText.languageName(of: pronunciation.language))
                .font(Font(PronunciationText.languageFont))
                .foregroundStyle(colorScheme.mutedCardInk)
                .padding(.horizontal, PronunciationText.languagePadding)
                .frame(height: PronunciationText.meaningLine)
                .background(RoundedRectangle(cornerRadius: 6).fill(colorScheme.cardInk.opacity(colorScheme == .dark ? 0.16 : 0.07)))
                .fixedSize()
            Text(pronunciation.meaning)
                .font(Font(PronunciationText.meaningFont))
                .foregroundStyle(colorScheme.mutedCardInk)
                .lineSpacing(PronunciationText.lineSpacing(of: PronunciationText.meaningFont, in: PronunciationText.meaningLine))
                .lineLimit(layout.meaningLines)
                .truncationMode(.tail)
                .frame(minHeight: PronunciationText.meaningLine, alignment: .leading)
                .cardInkShadow()
        }
        .frame(height: layout.meaningHeight, alignment: .topLeading)
    }

    private var spoken: AttributedString {
        var text = AttributedString(pronunciation.text)
        text.languageIdentifier = pronunciation.language
        return text
    }
}

private struct VoicePlayer: View {
    let voice: PillVoice
    let pace: Pronunciation.Pace
    let reducesMotion: Bool
    let actions: PillCardActions

    var body: some View {
        HStack(spacing: 10) {
            PlayButton(isPlaying: voice.isPlaying, action: actions.playback)
                .disabled(voice.peaks == nil)
            Waveform(voice: voice, reducesMotion: reducesMotion)
                .contentShape(Rectangle())
                .onTapGesture { if voice.peaks != nil { actions.playback() } }
            SlowToggle(isOn: pace == .slow, action: actions.pace)
        }
        .frame(height: PillLayout.player)
    }
}

private struct PlayButton: View {
    let isPlaying: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .offset(x: isPlaying ? 0 : 1)
                .frame(width: PillLayout.player, height: PillLayout.player)
                .background(Circle().fill(.blue))
                .contentShape(Circle())
        }
        .buttonStyle(PressedScale(scale: 0.92))
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(isPlaying ? "Parar" : "Escuchar")
        .help(isPlaying ? "Parar" : "Escuchar otra vez")
    }
}

private struct SlowToggle: View {
    let isOn: Bool
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "tortoise.fill")
                    .font(.system(size: 12, weight: .medium))
                Text("Despacio")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(isOn ? .white : colorScheme.cardInk)
            .padding(.leading, 8)
            .padding(.trailing, 10)
            .frame(height: 28)
            .background(Capsule().fill(isOn ? AnyShapeStyle(.blue) : AnyShapeStyle(colorScheme.cardInk.opacity(fill))))
            .contentShape(Capsule())
        }
        .buttonStyle(PressedScale(scale: 0.95))
        .animation(.easeOut(duration: 0.15), value: isOn)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .onHover { isHovered = $0 }
        .accessibilityLabel("Despacio")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .help(isOn ? "Volver a la velocidad normal" : "Escuchar despacio")
    }

    private var fill: Double {
        let rest = colorScheme == .dark ? 0.12 : 0.06
        return isHovered ? rest * 1.6 : rest
    }
}

private struct VoiceFailure: View {
    let reason: String
    let retry: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.orange)
            Text(reason)
                .font(Font(PillReason.font))
                .lineLimit(1)
                .truncationMode(.tail)
                .cardInkShadow()
            Spacer(minLength: 8)
            Button(action: retry) {
                Text("Reintentar")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(colorScheme.cardInk)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(Capsule().fill(colorScheme.cardInk.opacity(isHovered ? 0.14 : 0.08)))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressedScale(scale: 0.95))
            .onHover { isHovered = $0 }
        }
        .frame(height: PillLayout.player)
        .accessibilityElement(children: .contain)
    }
}

/// The voice's shape: it ripples while the voice is on its way, rises into the voice's
/// loudness once it arrives, and lights up as it plays.
private struct Waveform: View {
    private static let barWidth: CGFloat = 2.5
    private static let tallest: CGFloat = 24
    private static let lowest: CGFloat = 3
    private static let ripplePeriod: TimeInterval = 1.1
    private static let rippleLength: Double = 22
    let voice: PillVoice
    let reducesMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: isStill)) { timeline in
            HStack(spacing: 0) {
                ForEach(0..<PillVoice.barCount, id: \.self) { bar in
                    Capsule()
                        .frame(width: Self.barWidth, height: height(ofBar: bar, at: timeline.date))
                        .opacity(opacity(ofBar: bar, at: timeline.date))
                        .animation(reducesMotion ? nil : .spring(duration: 0.45, bounce: 0).delay(Double(bar) * 0.006),
                                   value: voice.peaks)
                        .frame(maxWidth: .infinity)
                }
            }
            .cardInkShadow()
        }
        .frame(height: 28)
        .accessibilityHidden(true)
    }

    private var isStill: Bool {
        reducesMotion ? !voice.isPlaying : !(voice == .arriving || voice.isPlaying)
    }

    private func height(ofBar bar: Int, at date: Date) -> CGFloat {
        guard let peaks = voice.peaks, peaks.indices.contains(bar) else {
            return Self.lowest + 1 + (reducesMotion ? 0 : 4 * ripple(ofBar: bar, at: date))
        }
        return Self.lowest + (Self.tallest - Self.lowest) * peaks[bar]
    }

    private func opacity(ofBar bar: Int, at date: Date) -> Double {
        guard let progress = voice.progress(at: date) else { return voice.peaks == nil ? 0.4 : 0.62 }
        return (Double(bar) + 0.5) / Double(PillVoice.barCount) <= progress ? 1 : 0.3
    }

    private func ripple(ofBar bar: Int, at date: Date) -> CGFloat {
        let phase = date.timeIntervalSinceReferenceDate / Self.ripplePeriod - Double(bar) / Self.rippleLength
        return CGFloat(max(0, sin(2 * .pi * phase)))
    }
}

private struct PressedScale: ButtonStyle {
    let scale: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

extension ColorScheme {
    var cardInk: Color {
        self == .dark ? .white : .black
    }

    var mutedCardInk: Color {
        self == .dark ? .white.opacity(0.72) : .black.opacity(0.55)
    }
}
