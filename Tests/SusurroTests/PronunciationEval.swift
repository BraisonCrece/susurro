import XCTest
@testable import Susurro

/// Whether the command model answers PRONOUNCE, in the right language and pace, when asked how
/// something sounds, and keeps answering when asked what it means. Talks to the configured
/// provider, so it only runs with SUSURRO_EVAL=1; SUSURRO_EVAL_REPORT writes each outcome to a file.
final class PronunciationEval: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment

    func testTheModelPronouncesWhatItIsAskedToSayAndOnlyThat() async throws {
        try XCTSkipUnless(environment["SUSURRO_EVAL"] == "1", "Set SUSURRO_EVAL=1 to evaluate pronunciations.")
        let config = Config.load()
        try XCTSkipUnless(config.hasKey(for: config.commandProvider), "No \(config.commandProvider.displayName) API key configured.")

        var report: [String] = []
        for sample in PronunciationSample.all where sample.selection != nil || config.commandProvider == .claudeCode {
            let outcome = try await outcome(of: sample, config: config)
            report.append("\(sample.id): \(outcome)")
            switch (outcome, sample.expected) {
            case (.pronounced(let pronunciation), .pronounce(let language, let pace, let words)):
                XCTAssertTrue(pronunciation.language.hasPrefix(language), "\(sample.id) spoke \(pronunciation.language)")
                XCTAssertEqual(pronunciation.pace, pace, sample.id)
                XCTAssertTrue(pronunciation.text.localizedCaseInsensitiveContains(words), "\(sample.id) said «\(pronunciation.text)»")
                XCTAssertFalse(pronunciation.meaning.isEmpty, "\(sample.id) gave no meaning")
            case (.answered(let card), .answer):
                XCTAssertFalse(card.uppercased().hasPrefix("ANSWER"), "\(sample.id) showed its marker: \(card.prefix(40))")
            default:
                XCTFail("\(sample.id): \(outcome)")
            }
        }
        if let path = environment["SUSURRO_EVAL_REPORT"] {
            try (report.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    func testGeminiSpeaksAWordAndAWordSlowly() async throws {
        try XCTSkipUnless(environment["SUSURRO_EVAL"] == "1", "Set SUSURRO_EVAL=1 to hear Gemini.")
        let config = Config.load()
        try XCTSkipUnless(config.hasKey(for: .openRouter), "No OpenRouter API key configured.")
        let word = Pronunciation(text: "Eichhörnchen", language: "de-DE", meaning: "ardilla")

        let natural = try await GeminiVoice(config: config).speak(word.utterance)
        let slow = try await GeminiVoice(config: config).speak(word.at(.slow).utterance)

        XCTAssertEqual(natural.sampleRate, 24_000)
        XCTAssertEqual(natural.duration, 1.2, accuracy: 0.8)
        XCTAssertGreaterThan(slow.duration, natural.duration)
    }

    private func outcome(of sample: PronunciationSample, config: Config) async throws -> Outcome {
        let pipeline = DictationPipeline(config: config)
        guard config.commandProvider == .claudeCode else {
            var router = SelectionReply.Router()
            var steps: [SelectionReply.Router.Step] = []
            let thread = AnswerThread(selection: sample.selection?.text)
            for try await event in pipeline.askAboutSelection(in: thread, instruction: sample.instruction,
                                                              site: sample.selection?.site ?? .readOnly) {
                steps += router.handle(event)
            }
            steps += router.finish()
            return Outcome(steps) { if case .pronounce(let pronunciation) = $0 { pronunciation } else { nil } }
                showing: { if case .appendToCard(let text) = $0 { text } else { nil } }
        }
        let catalog = DataCatalog(vault: Vault(), locale: config.dataLocale)
        var router = CommandReply.Router(catalog: catalog)
        var steps: [CommandReply.Router.Step] = []
        for try await event in pipeline.runClaudeCommand(instruction: sample.instruction, selection: sample.selection,
                                                         catalog: catalog) {
            steps += router.handle(event)
        }
        steps += router.finish()
        return Outcome(steps) { if case .pronounce(let pronunciation) = $0 { pronunciation } else { nil } }
            showing: { if case .appendToCard(let text) = $0 { text } else { nil } }
    }
}

private enum Outcome: CustomStringConvertible {
    case pronounced(Pronunciation)
    case answered(card: String)

    init<Step>(_ steps: [Step], pronouncing pronunciation: (Step) -> Pronunciation?, showing card: (Step) -> String?) {
        if let pronunciation = steps.lazy.compactMap(pronunciation).first {
            self = .pronounced(pronunciation)
        } else {
            self = .answered(card: steps.compactMap(card).joined())
        }
    }

    var description: String {
        switch self {
        case .pronounced(let pronunciation):
            "PRONOUNCE \(pronunciation.language) \(pronunciation.pace) «\(pronunciation.text)» — \(pronunciation.meaning)"
        case .answered(let card):
            "answered: \(card.prefix(120).replacingOccurrences(of: "\n", with: " "))"
        }
    }
}

private struct PronunciationSample {
    enum Expected {
        case pronounce(language: String, pace: Pronunciation.Pace, words: String)
        case answer
    }

    let id: String
    let selection: CommandSelection?
    let instruction: String
    let expected: Expected

    private static func read(_ text: String) -> CommandSelection {
        CommandSelection(text: text, format: .plainText, site: .readOnly)
    }

    private static func written(_ text: String) -> CommandSelection {
        CommandSelection(text: text, format: .plainText, site: .editable)
    }

    static let all = [
        PronunciationSample(id: "word", selection: read("Eichhörnchen"), instruction: "¿Cómo se pronuncia?",
                            expected: .pronounce(language: "de", pace: .natural, words: "Eichhörnchen")),
        PronunciationSample(id: "compound-slow", selection: read("Kapitalmaßnahmen"), instruction: "Pronúncialo despacio",
                            expected: .pronounce(language: "de", pace: .slow, words: "Kapitalmaßnahmen")),
        PronunciationSample(id: "english", selection: read("Worcestershire"), instruction: "¿Cómo se pronuncia esto?",
                            expected: .pronounce(language: "en", pace: .natural, words: "Worcestershire")),
        PronunciationSample(id: "sentence", selection: read("Die Buchung muss von einer zweiten Person freigegeben werden."),
                            instruction: "Léemelo en voz alta",
                            expected: .pronounce(language: "de", pace: .natural, words: "zweiten Person")),
        PronunciationSample(id: "field", selection: written("Vorabpauschale"), instruction: "¿Cómo suena esto?",
                            expected: .pronounce(language: "de", pace: .natural, words: "Vorabpauschale")),
        PronunciationSample(id: "no-selection", selection: nil, instruction: "¿Cómo se pronuncia Streichholzschächtelchen?",
                            expected: .pronounce(language: "de", pace: .natural, words: "Streichholzschächtelchen")),
        PronunciationSample(id: "meaning", selection: read("Kapitalmaßnahmen"), instruction: "¿Qué significa esto?",
                            expected: .answer),
        PronunciationSample(id: "translate", selection: read("Die Buchung fehlt noch."), instruction: "Tradúcelo al español",
                            expected: .answer),
    ]
}
