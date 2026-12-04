#if DEBUG
import AppKit
import SwiftUI

@MainActor
final class PillDemo: NSObject, NSApplicationDelegate {
    enum Variant: String, CaseIterable {
        case glass
        case glassReduced = "glass-reduced"
    }

    enum Stage: String, CaseIterable {
        case hold
        case handsFree = "hands-free"
        case processing
        case answer
        case askAgain = "ask-again"
        case thinkAgain = "think-again"
        case answerAgain = "answer-again"
        case longAnswer = "long-answer"
        case closeAnswer = "close-answer"
        case error
        case cancel
    }

    enum Backdrop: String, CaseIterable {
        case light, dark, colorful
    }

    struct Step: Equatable {
        let stage: Stage
        let backdrop: Backdrop
    }

    static let script = Backdrop.allCases.flatMap { backdrop in
        Stage.allCases.map { Step(stage: $0, backdrop: backdrop) }
    }

    private static let dwell: TimeInterval = 2.5
    private static let dictationBeforeCancel: TimeInterval = 1
    private static let pillLift: CGFloat = 60
    private let variant: Variant
    private lazy var pill = variant.makePill(rhythm: .live)
    private var backdrops: [Backdrop: NSWindow] = [:]
    private var primaryScreen: NSScreen { NSScreen.screens[0] }

    static func requested(by arguments: [String]) -> (any NSApplicationDelegate)? {
        guard let flag = arguments.firstIndex(of: "--pill-demo") else { return nil }
        guard let variant = arguments.dropFirst(flag + 1).first.flatMap(Variant.init(rawValue:)) else { exitWithUsage() }
        guard let folder = value(of: "--frames", in: arguments) else { return PillDemo(variant: variant) }
        let backdrop = value(of: "--backdrop", in: arguments).map(backdrop(named:)) ?? .light
        return PillFrames.Recording(variant: variant, backdrop: backdrop, folder: URL(fileURLWithPath: folder))
    }

    private static func backdrop(named name: String) -> Backdrop {
        guard let backdrop = Backdrop(rawValue: name) else { exitWithUsage() }
        return backdrop
    }

    private static func value(of option: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: option).flatMap { arguments.dropFirst($0 + 1).first }
    }

    private static func exitWithUsage() -> Never {
        let variants = Variant.allCases.map(\.rawValue).joined(separator: "|")
        let backdrops = Backdrop.allCases.map(\.rawValue).joined(separator: "|")
        let usage = "usage: Susurro --pill-demo \(variants) [--frames <folder> [--backdrop \(backdrops)]]\n"
        FileHandle.standardError.write(Data(usage.utf8))
        exit(64)
    }

    private init(variant: Variant) {
        self.variant = variant
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        openBackdrops()
        feedSyntheticSpeech()
        play(Self.script[...])
    }

    private func play(_ steps: ArraySlice<Step>) {
        guard let step = steps.first else { return NSApp.terminate(nil) }
        guard step.stage == .cancel else { return perform(step, then: steps.dropFirst()) }
        show(.hold, over: step.backdrop)
        after(Self.dictationBeforeCancel) { self.perform(step, then: steps.dropFirst()) }
    }

    private func perform(_ step: Step, then rest: ArraySlice<Step>) {
        show(step.stage, over: step.backdrop)
        announce(step)
        after(Self.dwell) { self.play(rest) }
    }

    private func show(_ stage: Stage, over backdrop: Backdrop) {
        guard let page = backdrops[backdrop]?.frame else { return }
        pill.enter(stage)
        placePill(on: page)
    }

    /// The pill rests near the bottom of its page, so the card has the page to grow into.
    private func placePill(on page: CGRect) {
        let band = PillLayout.pillBand
        pill.panel.setFrameOrigin(NSPoint(x: page.midX - band.midX,
                                          y: page.minY + Self.pillLift - (PillLayout.panel.maxY - band.midY)))
    }

    private func announce(_ step: Step) {
        let rect = CaptureRect(frame: pill.panel.frame, primaryScreenHeight: primaryScreen.frame.height)
        let line = "PILL-DEMO state=\(step.stage.rawValue) backdrop=\(step.backdrop.rawValue) rect=\(rect)\n"
        FileHandle.standardOutput.write(Data(line.utf8))
    }

    private func feedSyntheticSpeech() {
        let start = Date()
        let speech = Timer(timeInterval: 1.0 / 50, repeats: true) { [pill] _ in
            pill.update(level: SyntheticSpeech.rms(at: Date().timeIntervalSince(start)))
        }
        RunLoop.main.add(speech, forMode: .common)
    }

    private func openBackdrops() {
        for (index, backdrop) in Backdrop.allCases.enumerated() {
            backdrops[backdrop] = Self.openBackdrop(backdrop, in: backdropFrame(at: index))
        }
    }

    private func backdropFrame(at index: Int) -> CGRect {
        let visible = primaryScreen.visibleFrame
        let gap: CGFloat = 24
        let count = CGFloat(Backdrop.allCases.count)
        let width = min(470, (visible.width - (count + 1) * gap) / count)
        let rowStart = visible.midX - (count * width + (count - 1) * gap) / 2
        return CGRect(x: rowStart + CGFloat(index) * (width + gap), y: visible.minY + 48, width: width, height: 440)
    }

    static func openBackdrop(_ backdrop: Backdrop, in frame: CGRect) -> NSWindow {
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: BackdropPage(backdrop: backdrop))
        window.orderFrontRegardless()
        return window
    }

    private func after(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(work) }
    }
}

struct CaptureRect: CustomStringConvertible {
    private let left: Int
    private let top: Int
    private let right: Int
    private let bottom: Int

    init(frame: CGRect, primaryScreenHeight: CGFloat) {
        left = Int(frame.minX.rounded(.down))
        top = Int((primaryScreenHeight - frame.maxY).rounded(.down))
        right = Int(frame.maxX.rounded(.up))
        bottom = Int((primaryScreenHeight - frame.minY).rounded(.up))
    }

    var description: String { "\(left),\(top),\(right - left),\(bottom - top)" }
}

enum SyntheticSpeech {
    private static let phrase: TimeInterval = 1.6
    private static let breath: TimeInterval = 0.35
    private static let syllablesPerSecond = 4.5
    private static let roomNoise = -58.0
    private static let whisper = -50.0
    private static let shout = -20.0

    static func rms(at time: TimeInterval) -> Float {
        let decibels = isBreathing(at: time) ? roomNoise : voice(at: time)
        return Float(pow(10, decibels / 20))
    }

    private static func voice(at time: TimeInterval) -> Double {
        whisper + (shout - whisper) * syllable(at: time) * emphasis(at: time)
    }

    private static func isBreathing(at time: TimeInterval) -> Bool {
        time.truncatingRemainder(dividingBy: phrase + breath) >= phrase
    }

    private static func syllable(at time: TimeInterval) -> Double {
        pow(max(0, sin(2 * .pi * syllablesPerSecond * time)), 0.7)
    }

    private static func emphasis(at time: TimeInterval) -> Double {
        0.8 + 0.2 * sin(2 * .pi * 0.37 * time)
    }
}

extension PillDemo.Variant {
    @MainActor
    func makePill(rhythm: PillRhythm) -> GlassPill {
        switch self {
        case .glass: GlassPill(rhythm: rhythm, motion: .full)
        case .glassReduced: GlassPill(rhythm: rhythm, motion: .reduced)
        }
    }
}

extension PillDemo {
    /// Answers that stream in two words at a time, as fast as a quick model writes.
    enum Answers {
        static let pace: TimeInterval = 0.035
        static let translation = "¿Puedes revisar antes del viernes las operaciones corporativas de las carteras? "
            + "Todavía falta el apunte del dividendo de Allianz."
        static let english = "Could you check the corporate actions for the custody accounts by Friday? "
            + "The Allianz dividend booking is still missing."
        static let explanation = """
            Jonas anuncia dos cambios que empiezan la semana que viene:

            - **Principio de los cuatro ojos.** Cada apunte de una operación corporativa lo tiene que aprobar \
            una segunda persona antes de enviarlo al banco depositario.
            - **Conciliación diaria.** Las posiciones se cuadran cada día, no una vez por semana.

            Para ti, en la práctica:

            - Cuando registres un dividendo o un split, quedará pendiente hasta que alguien lo apruebe.
            - Si una conciliación no cuadra, tendrás que revisarla ese mismo día.
            - Las dudas, a Lena.

            El tono es informativo: no te pide nada ahora, solo avisa del cambio.
            """

        static func chunks(of text: String) -> [String] {
            var words: [String] = []
            for character in text {
                if words.isEmpty || (!character.isWhitespace && words[words.count - 1].last?.isWhitespace == true) {
                    words.append("")
                }
                words[words.count - 1].append(character)
            }
            return stride(from: 0, to: words.count, by: 2).map { words[$0..<min($0 + 2, words.count)].joined() }
        }
    }
}

extension GlassPill {
    private static var feed = 0

    func enter(_ stage: PillDemo.Stage) {
        switch stage {
        case .hold: showHolding()
        case .handsFree: showHandsFree()
        case .processing: showProcessing()
        case .answer: answer("Tradúcelo al español", PillDemo.Answers.translation)
        case .askAgain: listenForFollowUp()
        case .thinkAgain: thinkAboutFollowUp()
        case .answerAgain: answer("¿Y en inglés?", PillDemo.Answers.english)
        case .longAnswer: answer("Explícamelo", PillDemo.Answers.explanation)
        case .closeAnswer:
            Self.feed += 1
            closeAnswer()
        case .error: showError("Sin conexión con Groq")
        case .cancel: cancel()
        }
    }

    private func answer(_ instruction: String, _ text: String) {
        showAnswer(instruction: instruction)
        Self.feed += 1
        stream(PillDemo.Answers.chunks(of: text)[...], feed: Self.feed)
    }

    private func stream(_ chunks: ArraySlice<String>, feed: Int) {
        guard feed == Self.feed else { return }
        guard let chunk = chunks.first else { return finishAnswer() }
        appendAnswer(chunk)
        DispatchQueue.main.asyncAfter(deadline: .now() + PillDemo.Answers.pace) { [weak self] in
            MainActor.assumeIsolated { self?.stream(chunks.dropFirst(), feed: feed) }
        }
    }
}

private struct BackdropPage: View {
    let backdrop: PillDemo.Backdrop

    var body: some View {
        switch backdrop {
        case .light: TextPage(ink: .black, paper: .white)
        case .dark: TextPage(ink: .white, paper: Color(white: 0.12))
        case .colorful: ColorfulPattern()
        }
    }
}

private struct TextPage: View {
    private static let prose = """
        Thanks for the quick turnaround on the draft. I went through the numbers again this \
        morning and the second quarter still looks tighter than we planned, mostly because the \
        hardware order slipped by three weeks. If we move the launch to the first Monday of the \
        month we keep the review slot and nobody has to work through the weekend. Let me know \
        what you think before Thursday so I can update the calendar and tell the rest of the team.
        """
    let ink: Color
    let paper: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Re: launch plan")
                .font(.system(size: 20, weight: .semibold))
            Text(Self.prose)
                .font(.system(size: 14))
        }
        .foregroundStyle(ink)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(paper)
    }
}

private struct ColorfulPattern: View {
    private static let palette: [Color] = [.red, .orange, .yellow, .green, .mint, .cyan, .blue, .indigo, .purple, .pink]
    private static let stripe: CGFloat = 22
    private static let spacing: CGFloat = 48

    var body: some View {
        Canvas { context, size in
            Self.drawStripes(in: &context, size: size)
            Self.drawDots(in: &context, size: size)
        }
    }

    private static func drawStripes(in context: inout GraphicsContext, size: CGSize) {
        for (index, offset) in stride(from: -size.height, through: size.width, by: stripe).enumerated() {
            var band = Path()
            band.move(to: CGPoint(x: offset, y: size.height))
            band.addLine(to: CGPoint(x: offset + size.height, y: 0))
            context.stroke(band, with: .color(palette[index % palette.count]), lineWidth: stripe)
        }
    }

    private static func drawDots(in context: inout GraphicsContext, size: CGSize) {
        for row in 0...Int(size.height / spacing) {
            for column in 0...Int(size.width / spacing) {
                let dot = CGRect(x: CGFloat(column) * spacing + spacing / 2 - 7,
                                 y: CGFloat(row) * spacing + spacing / 2 - 7,
                                 width: 14, height: 14)
                context.fill(Circle().path(in: dot), with: .color((row + column).isMultiple(of: 2) ? .white : .black))
            }
        }
    }
}
#endif
