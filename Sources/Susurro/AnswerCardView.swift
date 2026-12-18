import AppKit
import SwiftUI

struct PillCardActions {
    let copy: () -> Void
    let close: () -> Void
    let playback: () -> Void
    let pace: () -> Void
    let retry: () -> Void
}

/// The answer card's content, laid out at the glass's frame as it moves.
struct AnswerCard: View {
    static let oldAnswerLeaves: TimeInterval = 0.12
    let answer: PillAnswer
    /// The answer's room once the card stops moving.
    let restingHeight: CGFloat
    let columnWidth: CGFloat
    let level: PillLevel
    let rhythm: PillRhythm
    let waveStart: Date
    let reducesMotion: Bool
    let actions: PillCardActions
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: PillLayout.cardHeaderGap) {
            header
                .frame(height: PillLayout.cardHeader)
            ZStack(alignment: .top) {
                content
                    .opacity(answer.isQuiet ? 0.35 : 1)
                    .animation(.easeOut(duration: 0.2), value: answer.isQuiet)
                    .id(answer.generation)
                    .transition(.asymmetric(insertion: .identity,
                                            removal: .opacity.animation(.easeOut(duration: Self.oldAnswerLeaves))))
            }
            if let failure = answer.failure {
                FailureLine(reason: failure)
                    .padding(.top, PillLayout.cardFailureGap - PillLayout.cardHeaderGap)
            }
        }
        .padding(EdgeInsets(top: PillLayout.cardTop, leading: PillLayout.cardSide,
                            bottom: PillLayout.cardBottom, trailing: PillLayout.cardSide))
        .foregroundStyle(colorScheme.cardInk)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(answer.pronunciation == nil ? "Respuesta de Susurro" : "Pronunciación")
    }

    @ViewBuilder private var content: some View {
        if let pronunciation = answer.pronunciation {
            if !answer.isHolding {
                PronunciationBody(pronunciation: pronunciation, voice: answer.voice, columnWidth: columnWidth,
                                  reducesMotion: reducesMotion, actions: actions)
            }
        } else {
            AnswerColumn(text: answer.text, restingHeight: restingHeight, onCopyAll: actions.copy)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: answer.pronunciation == nil ? "sparkles" : "speaker.wave.2.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.blue)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 13, height: 13)
            ZStack(alignment: .leading) {
                Text(answer.instruction)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(colorScheme.mutedCardInk)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .cardInkShadow()
                    .presence(answer.isQuiet ? 0 : 1)
                if answer.isQuiet {
                    HeaderMarks(thinking: answer.header == .thinking ? 1 : 0, level: level, rhythm: rhythm, waveStart: waveStart)
                        .id(reducesMotion ? "\(answer.header)" : "marks")
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 2) {
                CardButton(symbol: answer.isCopied ? "checkmark" : "doc.on.doc", label: "Copiar todo",
                           help: "Copiar todo (⌘C)", action: actions.copy)
                    .disabled(!answer.canCopy)
                CardButton(symbol: "xmark", label: "Cerrar", help: "Cerrar (Esc)", action: actions.close)
            }
            .padding(.trailing, -6)
            .presence(answer.isQuiet ? 0 : 1)
            .allowsHitTesting(!answer.isQuiet)
        }
    }

}

/// The pill's ink shadow, on dark glass only, as the mockup draws the card.
private struct CardInkShadow: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        if colorScheme == .dark {
            content.inkShadow()
        } else {
            content
        }
    }
}

extension View {
    func cardInkShadow() -> some View {
        modifier(CardInkShadow())
    }
}

/// One answer with its own scroll fades, so the next one starts unfaded.
private struct AnswerColumn: View {
    let text: String
    let restingHeight: CGFloat
    let onCopyAll: () -> Void
    @State private var fades = AnswerScroll.Fades(top: 0, bottom: 0)

    var body: some View {
        AnswerBody(text: text, restingHeight: restingHeight, onCopyAll: onCopyAll) { fades = $0 }
            .mask { FadingEdges(fades: fades) }
    }
}

private struct FadingEdges: View {
    let fades: AnswerScroll.Fades

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: fades.top)
            Rectangle()
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: fades.bottom)
        }
    }
}

/// While a follow-up is asked, the pill's voice marks speak in the header: bars that hear
/// the microphone, folding into three waving dots while the answer is on its way.
private struct HeaderMarks: View, Animatable {
    var thinking: CGFloat
    let level: PillLevel
    let rhythm: PillRhythm
    let waveStart: Date

    var animatableData: CGFloat {
        get { thinking }
        set { thinking = newValue }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: rhythm.isFrozen)) { timeline in
            let loudness = level.loudness(at: timeline.date)
            HStack(spacing: 3 + thinking) {
                ForEach(0..<PillLayout.barCount, id: \.self) { bar in
                    let heard = 5 + 9 * loudness * rhythm.sway(ofBar: bar, at: timeline.date)
                    let lift = rhythm.lift(ofDot: PillLayout.dot(ofMark: bar), at: timeline.date, since: waveStart)
                    Capsule()
                        .frame(width: 3 + thinking, height: heard + (4 - heard) * thinking)
                        .opacity(opacity(ofBar: bar))
                        .offset(y: -thinking * PillLayout.waveHeight * lift)
                }
            }
            .frame(height: PillLayout.cardHeader)
            .cardInkShadow()
        }
        .accessibilityHidden(true)
    }

    private func isMiddle(_ bar: Int) -> Bool {
        (1...PillLayout.dotCount).contains(bar)
    }

    /// The outer bars fade out once the marks are halfway to dots.
    private func opacity(ofBar bar: Int) -> Double {
        guard !isMiddle(bar), thinking >= 0.5 else { return 1 }
        return Double(max(0, 1 - (thinking - 0.5) * 4))
    }
}

private struct CardButton: View {
    let symbol: String
    let label: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(CardButtonStyle())
        .accessibilityLabel(label)
        .help(help)
    }
}

private struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        CardButtonFace(configuration: configuration)
    }
}

private struct CardButtonFace: View {
    let configuration: ButtonStyleConfiguration
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .foregroundStyle(isHovered ? colorScheme.cardInk : colorScheme.mutedCardInk)
            .background(Circle().fill(colorScheme.cardInk.opacity(isHovered ? (colorScheme == .dark ? 0.1 : 0.06) : 0)))
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: isHovered)
            .onHover { isHovered = $0 }
    }
}

private struct FailureLine: View {
    let reason: String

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
        }
        .frame(height: PillLayout.cardLine)
        .accessibilityElement(children: .combine)
    }
}

struct AnswerBody: NSViewRepresentable {
    let text: String
    let restingHeight: CGFloat
    let onCopyAll: () -> Void
    let onFades: (AnswerScroll.Fades) -> Void

    func makeNSView(context: Context) -> AnswerScrollView {
        AnswerScrollView()
    }

    func updateNSView(_ view: AnswerScrollView, context: Context) {
        view.textView.onCopyAll = onCopyAll
        view.onFades = onFades
        view.restingHeight = restingHeight
        view.show(text)
    }
}

/// Scrolls the answer once it outgrows the card, following the words as they stream in
/// until the reader scrolls away from the tail.
final class AnswerScrollView: NSScrollView {
    let textView = AnswerTextView.make()
    var onFades: (AnswerScroll.Fades) -> Void = { _ in }
    /// The height the card is growing or shrinking to: while it moves, the text keeps the
    /// place it will rest at instead of scrolling to fit the passing height.
    var restingHeight: CGFloat = 0 {
        didSet { if restingHeight != oldValue { settle() } }
    }
    private var markdown = ""
    private var followsTail = true
    private var readerOffset: CGFloat = 0
    private var isFollowing = false
    private var fades: AnswerScroll.Fades?

    override init(frame: NSRect) {
        super.init(frame: frame)
        drawsBackground = false
        borderType = .noBorder
        // Only a reader scrolling an answer taller than the card brings the scroller in, so
        // following the tail never flashes it.
        hasVerticalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        documentView = textView
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(clipScrolled), name: NSView.boundsDidChangeNotification,
                                               object: contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(keepOverlayScrollers),
                                               name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Overlay scrollers whatever the system prefers: a classic one, shown with a mouse
    /// connected, would stand in the card and take its width from the text.
    override var scrollerStyle: NSScroller.Style {
        get { super.scrollerStyle }
        set { super.scrollerStyle = .overlay }
    }

    override func scrollWheel(with event: NSEvent) {
        if AnswerScroll.overflows(visible: visibleAtRest, content: textView.frame.height) {
            hasVerticalScroller = true
        }
        super.scrollWheel(with: event)
    }

    @objc private func keepOverlayScrollers() {
        scrollerStyle = .overlay
    }

    func show(_ markdown: String) {
        guard markdown != self.markdown else { return }
        if !markdown.hasPrefix(self.markdown) { followsTail = true }
        self.markdown = markdown
        replaceChangedLines(with: AnswerMarkdown.attributed(markdown))
        settle()
    }

    override func layout() {
        super.layout()
        settle()
    }

    /// Only the line still streaming in changes, so a selection above it survives.
    private func replaceChangedLines(with next: NSAttributedString) {
        guard let storage = textView.textStorage else { return }
        let old = storage.string as NSString
        let new = next.string as NSString
        var common = 0
        while common < min(old.length, new.length), old.character(at: common) == new.character(at: common) {
            common += 1
        }
        let start = old.paragraphRange(for: NSRange(location: common, length: 0)).location
        // An edit of the storage moves the selection to its end; the reader's selection stays.
        let selection = textView.selectedRanges.map(\.rangeValue)
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: start, length: old.length - start),
                                  with: next.attributedSubstring(from: NSRange(location: start, length: new.length - start)))
        storage.endEditing()
        textView.selectedRanges = selection.map { range in
            let location = min(range.location, new.length)
            return NSValue(range: NSRange(location: location, length: min(range.length, new.length - location)))
        }
    }

    /// The text sits at the top of the clip view, as tall as its lines, whatever size the
    /// empty text view started at, and as wide as the card's column whatever a scroller takes.
    private func settle() {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return }
        textView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: textView.frame.height)
        layout.ensureLayout(for: container)
        textView.frame.size.height = layout.usedRect(for: container).height
        if followsTail { scrollToTheTail() }
        reportFades()
    }

    private func scrollToTheTail() {
        let tail = max(0, textView.frame.height - visibleAtRest)
        guard contentView.bounds.minY != tail else { return }
        isFollowing = true
        contentView.scroll(to: NSPoint(x: 0, y: tail))
        reflectScrolledClipView(contentView)
        isFollowing = false
    }

    @objc private func clipScrolled() {
        let offset = contentView.bounds.minY
        if !isFollowing, offset != readerOffset {
            followsTail = AnswerScroll.isAtTail(offset: offset, visible: visibleAtRest, content: textView.frame.height)
        }
        readerOffset = offset
        reportFades()
    }

    private var visibleAtRest: CGFloat {
        max(contentView.bounds.height, restingHeight)
    }

    private func reportFades() {
        let now = AnswerScroll.fades(offset: contentView.bounds.minY, visible: visibleAtRest, content: textView.frame.height)
        guard now != fades else { return }
        fades = now
        // Reported after SwiftUI's update pass, which may be the one that called show(_:).
        DispatchQueue.main.async { [onFades] in onFades(now) }
    }
}
