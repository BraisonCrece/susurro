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
    /// A saved datum or snippet landed in the focused app. Unlike dictations, it is not
    /// kept for ⌃⇧V: recalling it would leave personal data on the regular clipboard.
    case insertedSavedItem
    /// A saved item was chosen but the synthetic ⌘V was impossible; it waits, concealed,
    /// on the clipboard.
    case savedItemOnClipboard
    /// Command Mode with nothing selected inserted nothing, for the reason given.
    case refused(String)
    /// The instruction asked for saved data, but the user has saved none yet.
    case noSavedData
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
            let clean = try await withFallback(provider: config.cleanupProvider, model: config.cleanupModel) { model in
                try await client.cleanup(transcript: raw, provider: config.cleanupProvider, model: model,
                                         context: context, technical: technical, layout: layout,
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

    /// With a selection, the instruction transforms it. Without one, the model picks which
    /// saved datum or snippet to insert from their names, and the value is pasted locally.
    func runCommand(recording: Recording, selection: CommandSelection?, field: FieldKind = .unknown,
                    vault: KeychainVault = KeychainVault()) async -> DictationOutcome {
        defer { recording.removeFile() }
        let client = GroqClient(config: config)
        let instruction: String
        do {
            (instruction, _) = try await transcribeAndScreen(recording: recording, client: client)
        } catch {
            return .failed(error)
        }
        guard !instruction.isEmpty else { return .empty }
        guard let selection else {
            return await insertSavedItem(asked: instruction, into: field, from: vault, client: client)
        }

        // Unlike dictation, a failed command must never overwrite the user's selected text
        // with the raw spoken instruction.
        do {
            let reply = try await withFallback(provider: config.commandProvider, model: config.commandModel) { model in
                try await client.transform(selection: selection.text, instruction: instruction,
                                           provider: config.commandProvider, model: model)
            }
            guard let transformed = Self.normalizeCommandOutput(reply) else { throw EmptyRefinement() }
            let html: String?
            let customData: [(NSPasteboard.PasteboardType, Data)]
            switch selection.format {
            case .plainText:
                html = nil
                customData = []
            case .html:
                html = RichTextBridge.markdownToHTML(transformed)
                customData = []
            case .slackQuill:
                let delta = RichTextBridge.markdownToQuillDelta(transformed)
                let pickle = RichTextBridge.encodeWebCustomData([
                    ("public.utf8-plain-text", transformed),
                    (RichTextBridge.slackTextyKey, delta),
                ])
                html = nil
                customData = [(RichTextBridge.webCustomDataType, pickle)]
            }
            return await deliver(transformed, html: html, customData: customData, after: nil, refinerFailure: nil)
        } catch {
            NSLog("[Susurro] command failed: %@", error.localizedDescription)
            return .failed(error)
        }
    }

    /// The model rewrites the selection or answers about it, and the reply streams in as it is
    /// written. A failed or empty reply ends the stream with an error, so a replacement is only
    /// safe to paste once the stream has finished. With earlier questions in the thread, the
    /// new one follows up on them.
    func askAboutSelection(in thread: AnswerThread, instruction: String,
                           site: SelectionSite) -> AsyncThrowingStream<SelectionReply.Event, Error> {
        let client = GroqClient(config: config)
        let provider = config.commandProvider
        let followingUp = !thread.turns.isEmpty
        let site = Self.site(asking: thread, about: site)
        let system = PromptBuilder.selectionSystemPrompt(config: config, site: site, followingUp: followingUp)
        let user = followingUp
            ? PromptBuilder.followUpUserMessage(thread, instruction: instruction)
            : PromptBuilder.commandUserMessage(instruction: instruction, selection: thread.selection)
        return selectionReply(site: site) { model in
            client.streamChat(provider: provider, system: system, user: user, model: model)
        }
    }

    /// A follow-up is always answered: its card is open, and the selection was already asked about.
    static func site(asking thread: AnswerThread, about site: SelectionSite) -> SelectionSite {
        thread.turns.isEmpty ? site : .readOnly
    }

    /// `askAboutSelection` reading the reply from `chat`, which streams it for a model.
    func selectionReply(site: SelectionSite,
                        chat: @escaping @Sendable (String) -> AsyncThrowingStream<String, Error>)
        -> AsyncThrowingStream<SelectionReply.Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    // The fallback model only stands in before the first chunk: once text is on
                    // screen, a retry would append a second reply to it.
                    var (chunk, rest) = try await withFallback(provider: config.commandProvider,
                                                               model: config.commandModel) { model in
                        var reply = chat(model).makeAsyncIterator()
                        return (try await reply.next(), reply)
                    }
                    var parser = SelectionReply.Parser(site: site)
                    var hasText = false
                    func send(_ events: [SelectionReply.Event]) {
                        for event in events {
                            if case .text(let text) = event, !text.allSatisfy(\.isWhitespace) { hasText = true }
                            continuation.yield(event)
                        }
                    }
                    while let text = chunk {
                        send(parser.feed(text))
                        chunk = try await rest.next()
                    }
                    send(parser.finish())
                    guard hasText else { throw EmptyRefinement() }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func insertSavedItem(asked instruction: String, into field: FieldKind, from vault: KeychainVault,
                                 client: GroqClient) async -> DictationOutcome {
        let catalog: DataCatalog
        let reply: String
        do {
            catalog = DataCatalog(vault: try vault.load(), locale: config.dataLocale)
            reply = try await withFallback(provider: config.commandProvider, model: config.commandModel) { model in
                try await client.pickSavedItem(instruction: instruction, catalog: catalog,
                                               provider: config.commandProvider, model: model)
            }
        } catch {
            NSLog("[Susurro] saved item lookup failed: %@", error.localizedDescription)
            return .failed(error)
        }
        switch InsertPrompt.decision(from: reply, catalog: catalog) {
        case .insert(let id):
            guard let text = catalog.item(withID: id)?.text(for: field) else { return .refused("No lo tengo guardado") }
            return await MainActor.run {
                switch TextInjector.inject(text, customData: NSPasteboard.concealedMarker) {
                case .pasted: .insertedSavedItem
                case .clipboardFallback: .savedItemOnClipboard
                }
            }
        case .needsSelection:
            return .refused("Selecciona texto primero")
        case .missing(let what):
            return catalog.isEmpty ? .noSavedData : .refused("No tengo «\(what)» guardado")
        case .none:
            return catalog.isEmpty ? .noSavedData : .refused("No sé qué poner aquí")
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

    private func deliver(_ text: String, html: String? = nil,
                         customData: [(NSPasteboard.PasteboardType, Data)] = [],
                         after context: String?,
                         refinerFailure: Error?) async -> DictationOutcome {
        let text = Self.applyingLeadingSpace(to: text, after: context)
        return await MainActor.run {
            switch TextInjector.inject(text, html: html, customData: customData) {
            case .pasted:
                return refinerFailure.map { .injectedRaw(text, $0) } ?? .injected(text)
            case .clipboardFallback:
                return .clipboardOnly(text)
            }
        }
    }

    /// Groq rate-limits per model, so when the configured Groq model runs out of daily tokens
    /// (HTTP 429) the request still lands via the fallback model's own budget.
    private func withFallback<Reply>(provider: LLMProvider, model: String,
                                     _ call: (String) async throws -> Reply) async throws -> Reply {
        do {
            return try await call(model)
        } catch GroqClient.ClientError.http(.groq, 429, _)
            where provider == .groq && model != Config.fallbackCleanupModel {
            NSLog("[Susurro] %@ rate-limited, retrying with %@",
                  model, Config.fallbackCleanupModel)
            return try await call(Config.fallbackCleanupModel)
        }
    }

    /// Strips outer blank lines (and accidental `<selected_text>` wrapper tags some models
    /// echo) while preserving intentional leading indentation (code snippets, nested lists).
    static func normalizeCommandOutput(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .newlines)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<selected_text>") && trimmed.hasSuffix("</selected_text>") {
            text = String(trimmed.dropFirst("<selected_text>".count).dropLast("</selected_text>".count))
                .trimmingCharacters(in: .newlines)
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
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
