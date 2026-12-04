import CryptoKit
import XCTest
@testable import Susurro

final class ParagraphsEval: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment

    func testLongDictationsKeepTheirWordsWhenLaidOutInParagraphs() async throws {
        try XCTSkipUnless(environment["SUSURRO_EVAL"] == "1", "Set SUSURRO_EVAL=1 to evaluate the refiner against Groq.")
        let config = Config.load()
        try XCTSkipUnless(config.hasKey, "No Groq API key configured.")

        let refiner = EvalRefiner(config: config, baseline: Baseline(path: environment["SUSURRO_EVAL_BASELINE"]))
        var results: [EvalResult] = []
        for sample in EvalSample.all {
            results.append(try await refiner.compare(sample))
        }

        if let reportPath = environment["SUSURRO_EVAL_REPORT"] {
            try EvalReport(model: config.cleanupModel, results: results).markdown
                .write(toFile: reportPath, atomically: true, encoding: .utf8)
        }
        assertTargets(results)
    }

    private func assertTargets(_ results: [EvalResult]) {
        for result in results {
            XCTAssertEqual(result.layout, result.sample.kind == .shortControl ? .asDictated : .paragraphs,
                           "\(result.sample.id) went through the wrong gate")
            XCTAssertGreaterThanOrEqual(result.similarity, 0.93, "\(result.sample.id) rewrote words")
            XCTAssertTrue(result.keepsLists, "\(result.sample.id) lost its list")
            XCTAssertTrue(result.hasCleanLines, "\(result.sample.id) left trailing spaces")
        }
        for result in results where result.sample.kind == .multiIdea {
            XCTAssertGreaterThanOrEqual(result.paragraphsLaidOut, 2, "\(result.sample.id) stayed in one block")
        }
        XCTAssertGreaterThanOrEqual(EvalResult.meanSimilarity(of: results), 0.97)
    }
}

final class ParagraphsEvalMetricsTests: XCTestCase {
    func testPunctuationCaseAndLineBreaksDoNotCountAsRewrites() {
        XCTAssertEqual(EvalMetrics.similarity("hola equipo y luego lo segundo",
                                              "Hola, equipo.\n\nY luego, lo segundo."), 1)
    }

    func testEveryChangedWordLowersTheSimilarity() {
        let spoken = "uno dos tres cuatro cinco seis siete ocho nueve diez"
        let reworded = "uno dos tres cuatro cinco seis siete ocho nueve once"
        XCTAssertEqual(EvalMetrics.similarity(spoken, reworded), 0.9, accuracy: 0.0001)
    }

    func testListsAreNumberedOrDashedLines() {
        XCTAssertTrue(EvalMetrics.hasList("Para el coche:\n1. Cadenas\n2. Agua"))
        XCTAssertTrue(EvalMetrics.hasList("Compra:\n- Pan\n- Leche"))
        XCTAssertFalse(EvalMetrics.hasList("Hay que llevar uno, las cadenas; dos, el agua."))
    }

    func testTrailingSpacesAreSpottedOnAnyLine() {
        XCTAssertTrue(EvalMetrics.hasTrailingSpaces("Una idea.  \nOtra."))
        XCTAssertFalse(EvalMetrics.hasTrailingSpaces("Una idea.\n\nOtra."))
    }

    func testParagraphsAreSeparatedByBlankLines() {
        XCTAssertEqual(EvalMetrics.paragraphs(in: "Una idea."), 1)
        XCTAssertEqual(EvalMetrics.paragraphs(in: "Una idea.\n\nOtra idea.\n \n\nY otra."), 3)
        XCTAssertEqual(EvalMetrics.paragraphs(in: "Para el coche:\n1. Cadenas\n2. Agua"), 1)
    }
}

struct EvalResult {
    let sample: EvalSample
    let layout: TextLayout
    let asDictated: String
    let laidOut: String

    var similarity: Double { EvalMetrics.similarity(asDictated, laidOut) }
    var paragraphsAsDictated: Int { EvalMetrics.paragraphs(in: asDictated) }
    var paragraphsLaidOut: Int { EvalMetrics.paragraphs(in: laidOut) }
    var keepsLists: Bool { !EvalMetrics.hasList(asDictated) || EvalMetrics.hasList(laidOut) }
    var hasCleanLines: Bool { !EvalMetrics.hasTrailingSpaces(laidOut) }

    static func meanSimilarity(of results: [EvalResult]) -> Double {
        results.map(\.similarity).reduce(0, +) / Double(results.count)
    }
}

enum EvalMetrics {
    static func similarity(_ one: String, _ other: String) -> Double {
        let left = words(one), right = words(other)
        guard !left.isEmpty || !right.isEmpty else { return 1 }
        return 2 * Double(longestCommonSubsequence(left, right)) / Double(left.count + right.count)
    }

    static func paragraphs(in text: String) -> Int {
        text.split(separator: #/\n\s*\n/#).filter { !$0.allSatisfy(\.isWhitespace) }.count
    }

    static func hasList(_ text: String) -> Bool {
        text.split(separator: "\n").contains { $0.firstMatch(of: #/^(\d+\.|-) /#) != nil }
    }

    static func hasTrailingSpaces(_ text: String) -> Bool {
        text.split(separator: "\n").contains { $0.last?.isWhitespace == true }
    }

    static func words(_ text: String) -> [String] {
        String(text.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " })
            .split(separator: " ")
            .map(String.init)
    }

    private static func longestCommonSubsequence(_ left: [String], _ right: [String]) -> Int {
        var previous = Array(repeating: 0, count: right.count + 1)
        for word in left {
            var current = [0]
            for (index, other) in right.enumerated() {
                current.append(word == other ? previous[index] + 1 : max(previous[index + 1], current[index]))
            }
            previous = current
        }
        return previous[right.count]
    }
}

struct EvalRefiner {
    let config: Config
    let baseline: Baseline

    private var client: GroqClient { GroqClient(config: config) }

    func compare(_ sample: EvalSample) async throws -> EvalResult {
        let layout = Paragraphs.layout(for: sample.transcript, enabled: true, field: .unknown)
        let asDictated = try await baseline.output(for: baselineKey(of: sample)) {
            try await refine(sample, layout: .asDictated)
        }
        let laidOut = try await refine(sample, layout: layout)
        return EvalResult(sample: sample, layout: layout, asDictated: asDictated, laidOut: laidOut)
    }

    private func refine(_ sample: EvalSample, layout: TextLayout, retriesLeft: Int = 8) async throws -> String {
        do {
            return try await client.cleanup(transcript: sample.transcript, model: config.cleanupModel,
                                            context: sample.context, technical: false, layout: layout,
                                            detectedLanguage: sample.language)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } catch GroqClient.ClientError.http(_, 429, let body) where retriesLeft > 0 && !RateLimit.isDaily(body) {
            try await Task.sleep(for: RateLimit.suggestedWait(in: body))
            return try await refine(sample, layout: layout, retriesLeft: retriesLeft - 1)
        }
    }

    private func baselineKey(of sample: EvalSample) -> String {
        let prompt = PromptBuilder.systemPrompt(config: config, context: sample.context, technical: false,
                                                layout: .asDictated, detectedLanguage: sample.language)
        let digest = SHA256.hash(data: Data([config.cleanupModel, prompt, sample.transcript]
            .joined(separator: "\u{0}").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

enum RateLimit {
    static func isDaily(_ body: String) -> Bool {
        body.contains("per day") || body.contains("TPD")
    }

    static func suggestedWait(in body: String) -> Duration {
        guard let match = body.firstMatch(of: #/try again in (?:(\d+)m)?([\d.]+)s/#),
              let seconds = Double(match.2)
        else { return .seconds(20) }
        let minutes = match.1.flatMap { Double($0) } ?? 0
        return .seconds(minutes * 60 + seconds + 1)
    }
}

final class Baseline {
    private let file: URL?
    private var outputs: [String: String]

    init(path: String?) {
        file = path.map(URL.init(fileURLWithPath:))
        outputs = file
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
    }

    func output(for key: String, refining: () async throws -> String) async throws -> String {
        if let cached = outputs[key] { return cached }
        let output = try await refining()
        outputs[key] = output
        if let file { try JSONEncoder().encode(outputs).write(to: file) }
        return output
    }
}

struct EvalReport {
    let model: String
    let results: [EvalResult]

    var markdown: String {
        ([header, summary, targets, block] + results.map(section)).joined(separator: "\n\n") + "\n"
    }

    private var header: String {
        """
        # Refiner evaluation: paragraphs in long dictations

        Model `\(model)` · \(Date.now.formatted(.iso8601)) · \(results.count) synthetic Whisper-style \
        transcripts, each refined without the paragraphs block and with the production gate deciding.
        """
    }

    private var summary: String {
        let rows = results.map { result in
            "| \(result.sample.id) | \(result.sample.kind.rawValue) | \(EvalMetrics.words(result.sample.transcript).count) "
                + "| \(result.layout) | \(result.paragraphsAsDictated) | \(result.paragraphsLaidOut) "
                + "| \(String(format: "%.3f", result.similarity)) | \(result.keepsLists ? "yes" : "no") "
                + "| \(result.hasCleanLines ? "yes" : "no") |"
        }
        return (["| Sample | Kind | Words | Layout | ¶ without | ¶ with | Similarity | Lists kept | Clean lines |",
                 "|---|---|---:|---|---:|---:|---:|---|---|"] + rows).joined(separator: "\n")
    }

    private var targets: String {
        let multiIdea = results.filter { $0.sample.kind == .multiIdea }
        let split = multiIdea.filter { $0.paragraphsLaidOut >= 2 }.count
        let singleIdea = results.filter { $0.sample.kind == .singleIdea }
        let lowest = results.min { $0.similarity < $1.similarity }
        return """
        - Multi-idea samples in 2+ paragraphs: \(split)/\(multiIdea.count) (target: all)
        - Single-idea samples kept in one paragraph: \(singleIdea.filter { $0.paragraphsLaidOut == 1 }.count)/\(singleIdea.count) (soft target: all)
        - Mean word similarity: \(String(format: "%.3f", EvalResult.meanSimilarity(of: results))) (target: ≥ 0.97)
        - Lowest word similarity: \(String(format: "%.3f", lowest?.similarity ?? 0)) in \(lowest?.sample.id ?? "-") (target: ≥ 0.93)
        """
    }

    private var block: String {
        "## Paragraphs block\n\n```text\n\(PromptBuilder.paragraphsBlock)\n```"
    }

    private func section(_ result: EvalResult) -> String {
        let context = result.sample.context.map { "**Text before the cursor**\n\n```text\n\($0)\n```\n\n" } ?? ""
        return """
        ## \(result.sample.id) · \(result.sample.kind.rawValue) · similarity \(String(format: "%.3f", result.similarity))

        \(context)**Raw transcript**

        ```text
        \(result.sample.transcript)
        ```

        **Without the block** (\(result.paragraphsAsDictated) ¶)

        ```text
        \(result.asDictated)
        ```

        **With the production gate: \(result.layout)** (\(result.paragraphsLaidOut) ¶)

        ```text
        \(result.laidOut)
        ```
        """
    }
}
