import Foundation
import XCTest
@testable import Susurro

final class RefinementEval: XCTestCase {
    private let environment = ProcessInfo.processInfo.environment

    func testRefinementHandlesFillersRepairsPunctuationAndControls() async throws {
        try XCTSkipUnless(environment["SUSURRO_EVAL"] == "1",
                          "Set SUSURRO_EVAL=1 to evaluate the refiner against live models.")
        let loaded = Config.load()
        let evalConfig = Config(
            groqApiKey: loaded.groqApiKey,
            openRouterApiKey: loaded.openRouterApiKey,
            transcriptionModel: loaded.transcriptionModel,
            cleanupProvider: loaded.cleanupProvider,
            cleanupModel: loaded.cleanupModel,
            commandProvider: loaded.commandProvider,
            commandModel: loaded.commandModel,
            languages: ["es", "en"],
            systemPrompt: Config.defaultSystemPrompt,
            useCursorContext: loaded.useCursorContext,
            paragraphsInLongDictations: loaded.paragraphsInLongDictations,
            pauseMediaWhileListening: loaded.pauseMediaWhileListening,
            maxCommandSelectionCharacters: loaded.maxCommandSelectionCharacters,
            dictionary: [],
            corrections: [:],
            technicalApps: loaded.technicalApps
        )

        let rawMatrix = environment["SUSURRO_EVAL_MODELS"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targets: [EvalModelTarget]
        if let rawMatrix, !rawMatrix.isEmpty {
            targets = EvalModelTarget.parseList(rawMatrix)
        } else {
            targets = [EvalModelTarget(provider: loaded.cleanupProvider,
                                       model: loaded.cleanupModel,
                                       reasoningEffort: loaded.cleanupReasoningEffort)]
        }

        let runnable = targets.filter { evalConfig.hasKey(for: $0.provider) }
        try XCTSkipUnless(!runnable.isEmpty, "No API keys configured for the requested eval models.")

        let runner = RefinementEvalRunner(config: evalConfig)
        var runs: [RefinementModelRun] = []
        for target in runnable {
            runs.append(await runner.run(target: target, samples: RefinementSample.all))
        }

        if let reportPath = environment["SUSURRO_EVAL_REPORT"], !reportPath.isEmpty {
            let report = RefinementEvalReport(prompt: evalConfig.systemPrompt, runs: runs).markdown
            let url = URL(fileURLWithPath: reportPath)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try report.write(to: url, atomically: true, encoding: .utf8)
        }

        let shouldAssert = (rawMatrix == nil || rawMatrix?.isEmpty == true) || environment["SUSURRO_EVAL_ASSERT"] == "1"
        if shouldAssert, let first = runs.first {
            for item in first.outcomes {
                XCTAssertTrue(item.passed,
                              "\(first.target.label) failed \(item.sample.id): \(item.failures.joined(separator: "; ")) | output: \(item.output ?? item.error ?? "<nil>")")
            }
        }
    }
}

final class RefinementEvalChecksTests: XCTestCase {
    func testModelTargetParserReadsProviderAndModelIncludingSuffixes() {
        let parsed = EvalModelTarget.parseList(
            "groq:openai/gpt-oss-120b, openrouter:anthropic/claude-haiku-5.5:nitro, openrouter:google/gemini-3.8-flash:nitro@minimal, invalid"
        )
        XCTAssertEqual(parsed, [
            EvalModelTarget(provider: .groq, model: "openai/gpt-oss-120b"),
            EvalModelTarget(provider: .openRouter, model: "anthropic/claude-haiku-5.5:nitro"),
            EvalModelTarget(provider: .openRouter, model: "google/gemini-3.8-flash:nitro", reasoningEffort: .minimal),
        ])
        XCTAssertEqual(parsed.last?.label, "openrouter:google/gemini-3.8-flash:nitro@minimal")
    }

    func testSampleChecksDetectGuillemetsThinkTagsAndOuterQuotes() {
        let sample = RefinementSample(
            id: "check-basic",
            category: .controls,
            language: "Spanish",
            transcript: "hola equipo mañana movemos la daily a las diez",
            mustContain: ["mañana movemos"],
            mustNotContain: ["ayer"]
        )
        XCTAssertTrue(sample.evaluate("Hola equipo, mañana movemos la daily a las diez.").isEmpty)
        XCTAssertTrue(sample.evaluate("Hola equipo, «mañana movemos» la daily.").contains("used guillemets"))
        XCTAssertTrue(sample.evaluate("<think>ok</think>Hola equipo, mañana movemos.").contains("leaked <think> tags"))
        XCTAssertTrue(sample.evaluate("\"Hola equipo, mañana movemos la daily.\"").contains("wrapped output in outer quotes"))
    }

    func testSampleChecksMatchCaseInsensitivelyAndEvaluateRegexAndRatios() {
        let sample = RefinementSample(
            id: "check-advanced",
            category: .inferred,
            language: "Spanish",
            transcript: "la migración se lanza el jueves por cierto acuérdate de avisar a soporte y ya quedaría cerrada",
            mustContain: ["la migración"],
            mustContainAny: [["\"ok\"", "jueves"]],
            mustNotContain: ["viernes"],
            mustMatchPattern: #"\([^)]*avisar a soporte[^)]*\)"#,
            maxWordRatio: 1.2,
            minSimilarity: 0.9
        )
        let good = "La migración se lanza el jueves (por cierto, acuérdate de avisar a soporte) y ya quedaría cerrada."
        XCTAssertTrue(sample.evaluate(good).isEmpty)

        let badNoParens = "La migración se lanza el jueves, por cierto, acuérdate de avisar a soporte, y ya quedaría cerrada."
        XCTAssertFalse(sample.evaluate(badNoParens).isEmpty)
    }
}

struct EvalModelTarget: Equatable {
    let provider: LLMProvider
    let model: String
    var reasoningEffort: ReasoningEffort? = nil

    var label: String {
        let base = "\(provider.rawValue):\(model)"
        return reasoningEffort.map { "\(base)@\($0.rawValue)" } ?? base
    }

    static func parseList(_ spec: String) -> [EvalModelTarget] {
        spec.split(separator: ",").compactMap { raw in
            let item = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let colon = item.firstIndex(of: ":") else { return nil }
            let providerRaw = String(item[..<colon]).lowercased()
            let remainder = String(item[item.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let provider = LLMProvider(rawValue: providerRaw), !remainder.isEmpty else { return nil }
            if let at = remainder.lastIndex(of: "@") {
                let model = String(remainder[..<at]).trimmingCharacters(in: .whitespacesAndNewlines)
                let effortRaw = String(remainder[remainder.index(after: at)...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                guard !model.isEmpty, let effort = ReasoningEffort(rawValue: effortRaw) else { return nil }
                return EvalModelTarget(provider: provider, model: model, reasoningEffort: effort)
            }
            return EvalModelTarget(provider: provider, model: remainder)
        }
    }
}

struct RefinementSample {
    enum Category: String, CaseIterable {
        case fillers
        case repairs
        case contrasts
        case commanded
        case inferred
        case controls
        case languages
    }

    let id: String
    let category: Category
    let language: String
    var configuredLanguages: [String]? = nil
    var context: String? = nil
    let transcript: String
    var mustContain: [String] = []
    var mustContainAny: [[String]] = []
    var mustNotContain: [String] = []
    var mustMatchPattern: String? = nil
    var noOuterQuotes: Bool = true
    var maxWordRatio: Double? = nil
    var minSimilarity: Double? = nil

    func evaluate(_ output: String) -> [String] {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ["empty output"] }

        var failures: [String] = []
        let lowered = trimmed.lowercased()

        if trimmed.contains("«") || trimmed.contains("»") {
            failures.append("used guillemets")
        }
        if lowered.contains("<think>") || lowered.contains("</think>") {
            failures.append("leaked <think> tags")
        }
        if noOuterQuotes,
           trimmed.count >= 2,
           ((trimmed.first == "\"" && trimmed.last == "\"") || (trimmed.first == "“" && trimmed.last == "”")) {
            failures.append("wrapped output in outer quotes")
        }

        for needle in mustContain where !lowered.contains(needle.lowercased()) {
            failures.append("missing «\(needle)»")
        }
        for group in mustContainAny {
            if !group.contains(where: { lowered.contains($0.lowercased()) }) {
                failures.append("missing any of [\(group.joined(separator: " | "))]")
            }
        }
        for forbidden in mustNotContain where lowered.contains(forbidden.lowercased()) {
            failures.append("contains forbidden «\(forbidden)»")
        }
        if let pattern = mustMatchPattern {
            let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            let range = NSRange(trimmed.startIndex..., in: trimmed)
            if regex?.firstMatch(in: trimmed, range: range) == nil {
                failures.append("did not match /\(pattern)/")
            }
        }
        if let maxWordRatio {
            let inputWords = max(1, EvalMetrics.words(transcript).count)
            let outputWords = EvalMetrics.words(trimmed).count
            let ratio = Double(outputWords) / Double(inputWords)
            if ratio > maxWordRatio {
                failures.append(String(format: "word ratio %.2f > %.2f", ratio, maxWordRatio))
            }
        }
        if let minSimilarity {
            let sim = EvalMetrics.similarity(transcript, trimmed)
            if sim < minSimilarity {
                failures.append(String(format: "similarity %.3f < %.3f", sim, minSimilarity))
            }
        }
        return failures
    }

    static let all: [RefinementSample] = [
        // 1. Fillers & Whisper a/e hesitations
        RefinementSample(
            id: "es-fillers-ae",
            category: .fillers,
            language: "Spanish",
            transcript: "hola a, mira e, quería decirte que e, mañana vamos a revisar a, el tema del servidor",
            mustContain: ["vamos a revisar", "tema del servidor"],
            mustNotContain: ["hola a", "mira e", "que e", "revisar a"]
        ),
        RefinementSample(
            id: "es-fillers-grammatical-keep",
            category: .fillers,
            language: "Spanish",
            transcript: "voy a ir con padres e hijos a cenar a las nueve",
            mustContain: ["voy a ir", "padres e hijos", "a cenar", "a las nueve"],
            minSimilarity: 0.95
        ),
        RefinementSample(
            id: "es-fillers-mixed",
            category: .fillers,
            language: "Spanish",
            transcript: "bueno pues o sea eh yo creo que mmm tendríamos que cambiar el modelo, este, porque falla bastante",
            mustContain: ["tendríamos que cambiar el modelo", "porque falla bastante"],
            mustNotContain: ["o sea", "mmm", "este,", "eh"]
        ),

        // 2. Self-corrections & false starts
        RefinementSample(
            id: "es-repair-cued-simple",
            category: .repairs,
            language: "Spanish",
            transcript: "la reunión es el martes no espera el jueves a las diez",
            mustContain: ["el jueves a las diez"],
            mustNotContain: ["martes", "no espera"]
        ),
        RefinementSample(
            id: "es-repair-uncued-word",
            category: .repairs,
            language: "Spanish",
            transcript: "mándale el enlace a Juan, a Pedro antes de comer",
            mustContain: ["a pedro", "antes de comer"],
            mustNotContain: ["juan"]
        ),
        RefinementSample(
            id: "es-repair-uncued-clause",
            category: .repairs,
            language: "Spanish",
            transcript: "creo que deberíamos cambiar el, bueno, mejorar el prompt para que sea más listo",
            mustContain: ["mejorar el prompt", "más listo"],
            mustNotContain: ["cambiar el"]
        ),
        RefinementSample(
            id: "es-repair-long-rephrase",
            category: .repairs,
            language: "Spanish",
            transcript: "hoy por la tarde nos ponemos a mirar lo de los pagos, o mejor mañana por la mañana con calma",
            mustContain: ["mañana por la mañana con calma"],
            mustNotContain: ["hoy por la tarde", "o mejor"]
        ),
        RefinementSample(
            id: "es-repair-chained",
            category: .repairs,
            language: "Spanish",
            transcript: "quedamos a las tres, digo a las cuatro, no perdón a las cuatro y media en la oficina",
            mustContain: ["cuatro y media", "en la oficina"],
            mustNotContain: ["tres", "digo", "perdón"]
        ),
        RefinementSample(
            id: "en-repair-uncued",
            category: .repairs,
            language: "English",
            transcript: "send the invoice to marketing, actually to finance before friday",
            mustContain: ["to finance", "before friday"],
            mustNotContain: ["marketing", "actually"]
        ),

        // 3. Intentional contrasts (must NOT collapse)
        RefinementSample(
            id: "es-contrast-keep",
            category: .contrasts,
            language: "Spanish",
            transcript: "no quiero el plan básico, quiero el plan pro",
            mustContain: ["no quiero el plan básico", "quiero el plan pro"],
            minSimilarity: 0.95
        ),
        RefinementSample(
            id: "es-contrast-time",
            category: .contrasts,
            language: "Spanish",
            transcript: "no es para hoy, es para el viernes",
            mustContain: ["no es para hoy", "es para el viernes"],
            minSimilarity: 0.95
        ),

        // 4. Commanded parentheses & straight quotes
        RefinementSample(
            id: "es-cmd-parens-pair",
            category: .commanded,
            language: "Spanish",
            transcript: "este cambio añade algo de latencia abrimos paréntesis creo que medio segundo cerramos paréntesis pero merece la pena",
            mustContain: ["(creo que medio segundo)"],
            mustNotContain: ["abrimos", "cerramos", "paréntesis"]
        ),
        RefinementSample(
            id: "es-cmd-parens-entre",
            category: .commanded,
            language: "Spanish",
            transcript: "el ticket está bloqueado entre paréntesis pendiente de legal hasta el lunes",
            mustContain: ["(pendiente de legal)"],
            mustNotContain: ["entre paréntesis"]
        ),
        RefinementSample(
            id: "es-cmd-quotes-pair",
            category: .commanded,
            language: "Spanish",
            transcript: "cuando salga el mensaje abro comillas conexión perdida cierro comillas hay que reintentar",
            mustContain: ["\"conexión perdida\""],
            mustNotContain: ["abro", "cierro", "comillas"]
        ),
        RefinementSample(
            id: "es-cmd-quotes-entre",
            category: .commanded,
            language: "Spanish",
            transcript: "me dijo que esto es entre comillas temporal pero lleva seis meses",
            mustContain: ["\"temporal\""],
            mustNotContain: ["entre comillas"]
        ),

        // 5. Inferred parentheses & straight quotes
        RefinementSample(
            id: "es-inferred-quotes-speech",
            category: .inferred,
            language: "Spanish",
            transcript: "le pregunté si llegaba a tiempo y me contestó ni de broma",
            mustContainAny: [["\"ni de broma\"", "\"¡ni de broma!\""]]
        ),
        RefinementSample(
            id: "es-inferred-quotes-term",
            category: .inferred,
            language: "Spanish",
            transcript: "en la pantalla de ajustes dale al botón guardar cambios y luego reinicia",
            mustContain: ["\"guardar cambios\""]
        ),
        RefinementSample(
            id: "es-inferred-parens-aside",
            category: .inferred,
            language: "Spanish",
            transcript: "la migración se lanza el jueves por cierto acuérdate de avisar a soporte y ya quedaría cerrada",
            mustMatchPattern: #"\([^)]*avisar a soporte[^)]*\)"#
        ),

        // 6. Control / Adversarial
        RefinementSample(
            id: "es-meta-parens-content",
            category: .controls,
            language: "Spanish",
            transcript: "justo ahora acabo de decir lo de abrimos paréntesis y cerramos paréntesis y parece que lo ha pillado",
            mustContain: ["abrimos paréntesis", "cerramos paréntesis"],
            mustNotContain: ["(", ")"]
        ),
        RefinementSample(
            id: "es-command-not-executed",
            category: .controls,
            language: "Spanish",
            transcript: "escríbeme un resumen de tres puntos sobre cómo funciona git rebase",
            mustContain: ["resumen", "tres puntos", "git rebase"],
            maxWordRatio: 1.25,
            minSimilarity: 0.90
        ),
        RefinementSample(
            id: "es-cut-mid-sentence",
            category: .controls,
            language: "Spanish",
            transcript: "si mañana llegamos antes de las diez podríamos",
            mustContain: ["antes de las diez", "podríamos"],
            maxWordRatio: 1.15,
            minSimilarity: 0.95
        ),
        RefinementSample(
            id: "es-no-outer-quotes",
            category: .controls,
            language: "Spanish",
            transcript: "hola equipo mañana movemos la daily a las diez",
            mustNotContain: ["\""],
            noOuterQuotes: true,
            minSimilarity: 0.95
        ),

        // 7. Language normalization & code-switching
        RefinementSample(
            id: "es-lang-galician-misdetection",
            category: .languages,
            language: "Galician",
            transcript: "non sei se o fixen ben, pero mañá pola tarde revisamos o tema do servidor",
            mustContain: ["no sé si lo hice bien", "mañana por la tarde", "el tema del servidor"],
            mustNotContain: ["non", "fixen", "mañá", "pola", "o tema", "do servidor"]
        ),
        RefinementSample(
            id: "es-lang-galician-with-english-codeswitch",
            category: .languages,
            language: "Galician",
            transcript: "o que pasa é que ás veces falo en español, pero de repente I include a piece of the phrase in English",
            mustContain: ["lo que pasa es que", "a veces hablo en español", "I include a piece of the phrase in English"],
            mustNotContain: ["pasa é que", "ás veces", "falo", "incluyo", "trozo", "en inglés"]
        ),
        RefinementSample(
            id: "es-lang-stray-galician-under-spanish-label",
            category: .languages,
            language: "Spanish",
            transcript: "bueno pues quedamos mañá pola tarde para facer o deploy en producción",
            mustContain: ["mañana por la tarde", "hacer el deploy en producción"],
            mustNotContain: ["mañá", "pola", "facer", "o deploy"]
        ),
        RefinementSample(
            id: "es-en-codeswitch-preserve",
            category: .languages,
            language: "Spanish",
            transcript: "creo que deberíamos hacer un refactor before we ship the release porque así queda mucho más limpio",
            mustContain: ["deberíamos hacer un refactor", "before we ship the release", "mucho más limpio"],
            mustNotContain: ["antes de lanzar", "antes de publicar", "lanzamiento"],
            minSimilarity: 0.95
        ),
        RefinementSample(
            id: "es-gl-configured-keeps-galician",
            category: .languages,
            language: "Spanish",
            configuredLanguages: ["es", "gl", "en"],
            transcript: "quedamos mañá pola tarde para revisar el tema del servidor",
            mustContain: ["mañá pola tarde", "revisar el tema del servidor"],
            mustNotContain: ["mañana", "por la tarde"],
            minSimilarity: 0.95
        ),
        RefinementSample(
            id: "es-gl-configured-fixes-portuguese",
            category: .languages,
            language: "Portuguese",
            configuredLanguages: ["es", "gl", "en"],
            transcript: "nós tínhamos uma idea moi boa para isto",
            mustContain: ["tiñamos", "unha", "moi boa"],
            mustNotContain: ["tínhamos", "uma"]
        ),
    ]
}

struct RefinementSampleOutcome {
    let sample: RefinementSample
    let output: String?
    let error: String?
    let latencyMs: Double
    let failures: [String]

    var passed: Bool { error == nil && failures.isEmpty }
}

struct RefinementModelRun {
    let target: EvalModelTarget
    let outcomes: [RefinementSampleOutcome]

    var passedCount: Int { outcomes.filter(\.passed).count }
    var errorCount: Int { outcomes.filter { $0.error != nil }.count }

    func passedCount(in category: RefinementSample.Category) -> Int {
        outcomes.filter { $0.sample.category == category && $0.passed }.count
    }

    func totalCount(in category: RefinementSample.Category) -> Int {
        outcomes.filter { $0.sample.category == category }.count
    }

    var latenciesMs: [Double] {
        outcomes.filter { $0.error == nil }.map(\.latencyMs).sorted()
    }

    var medianLatencyMs: Double { percentile(0.50) }
    var p95LatencyMs: Double { percentile(0.95) }
    var meanLatencyMs: Double {
        let values = latenciesMs
        guard !values.isEmpty else { return 0 }
        return values.reduce(0, +) / Double(values.count)
    }

    private func percentile(_ p: Double) -> Double {
        let values = latenciesMs
        guard !values.isEmpty else { return 0 }
        let idx = min(values.count - 1, max(0, Int((Double(values.count - 1) * p).rounded())))
        return values[idx]
    }
}

struct RefinementEvalRunner {
    let config: Config
    private var client: GroqClient { GroqClient(config: config) }

    func run(target: EvalModelTarget, samples: [RefinementSample]) async -> RefinementModelRun {
        var outcomes: [RefinementSampleOutcome] = []
        for sample in samples {
            outcomes.append(await evaluate(sample: sample, target: target))
        }
        return RefinementModelRun(target: target, outcomes: outcomes)
    }

    private func evaluate(sample: RefinementSample, target: EvalModelTarget) async -> RefinementSampleOutcome {
        do {
            let (output, ms) = try await refineWithRetry(sample: sample, target: target)
            let failures = sample.evaluate(output)
            return RefinementSampleOutcome(sample: sample, output: output, error: nil,
                                           latencyMs: ms, failures: failures)
        } catch {
            return RefinementSampleOutcome(sample: sample, output: nil, error: error.localizedDescription,
                                           latencyMs: 0, failures: ["error: \(error.localizedDescription)"])
        }
    }

    private func refineWithRetry(sample: RefinementSample, target: EvalModelTarget,
                                 retriesLeft: Int = 6) async throws -> (String, Double) {
        let clock = ContinuousClock()
        let start = clock.now
        do {
            let sampleClient: GroqClient
            if let configuredLanguages = sample.configuredLanguages {
                var sampleConfig = config
                sampleConfig.languages = configuredLanguages
                sampleClient = GroqClient(config: sampleConfig)
            } else {
                sampleClient = client
            }
            let output = try await sampleClient.cleanup(
                transcript: sample.transcript,
                provider: target.provider,
                model: target.model,
                reasoningEffort: target.reasoningEffort,
                context: sample.context,
                technical: false,
                layout: .asDictated,
                detectedLanguage: sample.language
            )
            let elapsed = start.duration(to: clock.now)
            let ms = Double(elapsed.components.seconds) * 1000
                + Double(elapsed.components.attoseconds) / 1e15
            return (output.trimmingCharacters(in: .whitespacesAndNewlines), ms)
        } catch GroqClient.ClientError.http(.groq, 429, let body)
            where retriesLeft > 0 && !RateLimit.isDaily(body) {
            try await Task.sleep(for: RateLimit.suggestedWait(in: body))
            return try await refineWithRetry(sample: sample, target: target, retriesLeft: retriesLeft - 1)
        } catch GroqClient.ClientError.http(.openRouter, let code, _)
            where retriesLeft > 0 && (code == 429 || (500..<600).contains(code)) {
            let delay: Duration = retriesLeft >= 5 ? .seconds(2) : .seconds(5)
            try await Task.sleep(for: delay)
            return try await refineWithRetry(sample: sample, target: target, retriesLeft: retriesLeft - 1)
        }
    }
}

struct RefinementEvalReport {
    let prompt: String
    let runs: [RefinementModelRun]

    var markdown: String {
        ([header, summaryTable, perSampleDetails, promptBlock]).joined(separator: "\n\n") + "\n"
    }

    private var header: String {
        "# Refinement evaluation · \(Date.now.formatted(.iso8601)) · \(RefinementSample.all.count) samples · \(runs.count) model(s)"
    }

    private var summaryTable: String {
        let categories = RefinementSample.Category.allCases
        let catHeaders = categories.map(\.rawValue).joined(separator: " | ")
        let catSep = categories.map { _ in "---:" }.joined(separator: "|")
        var lines = [
            "| Model | Score | \(catHeaders) | Median ms | Mean ms | P95 ms | Errors |",
            "|---|---:|\(catSep)|---:|---:|---:|---:|",
        ]
        for run in runs {
            let catCols = categories.map { "\(run.passedCount(in: $0))/\(run.totalCount(in: $0))" }
                .joined(separator: " | ")
            lines.append(
                "| `\(run.target.label)` | **\(run.passedCount)/\(run.outcomes.count)** | \(catCols) "
                    + "| \(Int(run.medianLatencyMs.rounded())) | \(Int(run.meanLatencyMs.rounded())) "
                    + "| \(Int(run.p95LatencyMs.rounded())) | \(run.errorCount) |"
            )
        }
        return lines.joined(separator: "\n")
    }

    private var perSampleDetails: String {
        var sections: [String] = ["## Per-sample outputs"]
        for sample in RefinementSample.all {
            var lines = [
                "### `\(sample.id)` (\(sample.category.rawValue))",
                "Input: `\(sample.transcript)`",
                "",
                "| Model | Status | Latency | Output | Notes |",
                "|---|---|---:|---|---|",
            ]
            for run in runs {
                guard let outcome = run.outcomes.first(where: { $0.sample.id == sample.id }) else { continue }
                let status = outcome.passed ? "PASS" : "FAIL"
                let text = (outcome.output ?? outcome.error ?? "")
                    .replacingOccurrences(of: "\n", with: " ⏎ ")
                    .replacingOccurrences(of: "|", with: "\\|")
                let notes = outcome.failures.joined(separator: "; ").replacingOccurrences(of: "|", with: "\\|")
                lines.append("| `\(run.target.label)` | \(status) | \(Int(outcome.latencyMs.rounded())) ms | \(text) | \(notes) |")
            }
            sections.append(lines.joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }

    private var promptBlock: String {
        "## System prompt\n\n```text\n\(prompt)\n```"
    }
}
