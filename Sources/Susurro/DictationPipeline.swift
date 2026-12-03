import AppKit

/// Result of the cloud half of a dictation, for the UI layer to present. Cases that
/// delivered text carry it, so the UI can offer it again ("Copiar último dictado").
enum DictationOutcome {
    /// Text landed in the focused app.
    case injected(String)
    /// The refiner failed, so the raw transcript landed instead — unpolished beats lost.
    case injectedRaw(String, Error)
    /// Nothing worth pasting came back.
    case empty
    /// Text was ready but the synthetic ⌘V was impossible (Accessibility grant missing or
    /// silently invalidated by TCC); it was left on the clipboard instead.
    case clipboardOnly(String)
    /// Transcription or command transformation failed: there is nothing to deliver.
    case failed(Error)
}

/// Runs one recording through transcribe → refine/transform → inject. UI-free: it reports a
/// DictationOutcome and the caller decides how to present it.
struct DictationPipeline {
    let config: Config

    /// The refiner rewrote a non-empty transcript into nothing — it ate the dictation.
    struct EmptyRefinement: LocalizedError {
        var errorDescription: String? { "el refinador devolvió una respuesta vacía" }
    }

    func run(recording: Recording, context: String?, technical: Bool,
             field: FieldKind) async -> DictationOutcome {
        defer { recording.removeFile() }
        let client = GroqClient(config: config)
        let (raw, detectedLanguage): (String, String?)
        do {
            (raw, detectedLanguage) = try await transcribeAndScreen(recording: recording, client: client)
        } catch {
            return .failed(error)
        }
        guard !raw.isEmpty else { return .empty }
        let layout = Paragraphs.layout(for: raw, enabled: config.paragraphsInLongDictations, field: field)

        // Refinement is an enhancement, never a gate: once Whisper heard the words, text
        // WILL land. If the refiner errors out or eats the transcript, the raw transcript
        // is delivered as-is — the words are the user's, the polish is optional.
        do {
            let clean = try await withFallback { model in
                try await client.cleanup(transcript: raw, model: model, context: context,
                                         technical: technical, layout: layout,
                                         detectedLanguage: detectedLanguage)
            }
            .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { throw EmptyRefinement() }
            return await deliver(clean, after: context, refinerFailure: nil)
        } catch {
            NSLog("[Susurro] refiner failed, delivering raw transcript: %@",
                  error.localizedDescription)
            return await deliver(raw, after: context, refinerFailure: error)
        }
    }

    func runCommand(recording: Recording, selection: String) async -> DictationOutcome {
        defer { recording.removeFile() }
        let client = GroqClient(config: config)
        let instruction: String
        do {
            (instruction, _) = try await transcribeAndScreen(recording: recording, client: client)
        } catch {
            return .failed(error)
        }
        guard !instruction.isEmpty else { return .empty }

        // Unlike dictation, a failed command must never overwrite the user's selected text
        // with the raw spoken instruction.
        do {
            let reply = try await withFallback { model in
                try await client.transform(selection: selection, instruction: instruction, model: model)
            }
            guard let transformed = Self.normalizeCommandOutput(reply) else { throw EmptyRefinement() }
            return await deliver(transformed, after: nil, refinerFailure: nil)
        } catch {
            NSLog("[Susurro] command failed: %@", error.localizedDescription)
            return .failed(error)
        }
    }

    private func transcribeAndScreen(recording: Recording,
                                     client: GroqClient) async throws -> (text: String, language: String?) {
        let transcription = try await client.transcribe(fileURL: recording.fileURL)
        let screened = HallucinationGuard.screen(transcription)
        logDroppedHallucinations(in: screened)
        // Known mishearings get fixed deterministically before the LLM looks at the
        // transcript: the LLM sees the right spelling, and so does the raw fallback.
        let raw = Corrections.apply(config.corrections, to: screened.text)
        return (raw, transcription.language)
    }

    private func logDroppedHallucinations(in screened: ScreenedTranscript) {
        guard screened.droppedAnything else { return }
        NSLog("[Susurro] dropped hallucinated segments: %ld silent, %ld phantom phrases",
              screened.droppedSilentSegments, screened.droppedPhantomSegments)
    }

    private func deliver(_ text: String, after context: String?,
                         refinerFailure: Error?) async -> DictationOutcome {
        let text = Self.applyingLeadingSpace(to: text, after: context)
        return await MainActor.run {
            switch TextInjector.inject(text) {
            case .pasted:
                return refinerFailure.map { .injectedRaw(text, $0) } ?? .injected(text)
            case .clipboardFallback:
                return .clipboardOnly(text)
            }
        }
    }

    /// Groq rate-limits per model, so when the configured model runs out of daily tokens
    /// (HTTP 429) the request still lands via the fallback model's own budget.
    private func withFallback(_ call: (String) async throws -> String) async throws -> String {
        do {
            return try await call(config.cleanupModel)
        } catch GroqClient.ClientError.http(429, _)
            where config.cleanupModel != Config.fallbackCleanupModel {
            NSLog("[Susurro] %@ rate-limited, retrying with %@",
                  config.cleanupModel, Config.fallbackCleanupModel)
            return try await call(Config.fallbackCleanupModel)
        }
    }

    /// Strips outer blank lines that models sometimes wrap around a reply while preserving
    /// intentional leading indentation (for example when transforming a code snippet).
    static func normalizeCommandOutput(_ raw: String) -> String? {
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return raw.trimmingCharacters(in: .newlines)
    }

    /// A leading space is added only when the character before the caret could actually be
    /// read and requires one ("…jueves." + "Además…"). With no readable context the text is
    /// pasted verbatim: a wrongly added space at a line start is worse than a missing one
    /// after a period.
    static func applyingLeadingSpace(to text: String, after context: String?) -> String {
        guard let previous = context?.last, let first = text.first else { return text }
        guard !previous.isWhitespace else { return text }
        let noSpaceAfter: Set<Character> = ["(", "[", "{", "¿", "¡", "\"", "'", "«", "/", "@", "#", "-", "_"]
        guard !noSpaceAfter.contains(previous) else { return text }
        guard first.isLetter || first.isNumber || first == "¿" || first == "¡" else { return text }
        return " " + text
    }
}
