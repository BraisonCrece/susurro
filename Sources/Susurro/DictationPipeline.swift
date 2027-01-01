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
            let clean: String
            if config.cleanupProvider == .claudeCode {
                let system = PromptBuilder.systemPrompt(config: config, context: context,
                                                        technical: technical, layout: layout,
                                                        detectedLanguage: detectedLanguage)
                clean = try await ClaudeCodeClient(config: config)
                    .cleanup(system: system, transcript: raw, model: config.cleanupModel,
                             reasoningEffort: config.cleanupReasoningEffort)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                clean = try await withFallback(provider: config.cleanupProvider, model: config.cleanupModel) { model in
                    let effort = model == config.cleanupModel ? config.cleanupReasoningEffort : nil
                    return try await client.cleanup(transcript: raw, provider: config.cleanupProvider, model: model,
                                                    reasoningEffort: effort, context: context, technical: technical,
                                                    layout: layout, detectedLanguage: detectedLanguage)
                }
                .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !clean.isEmpty else { throw EmptyRefinement() }
            return await deliver(clean, after: context, refinerFailure: nil)
        } catch {
            NSLog("[Susurro] refiner failed, delivering raw transcript: %@",
                  error.localizedDescription)
            return await deliver(raw, after: context, refinerFailure: error)
        }
    }

    /// Command Mode with nothing selected: the model picks which saved datum or snippet to
    /// insert from their names, and the value is pasted locally.
    func runCommand(recording: Recording, field: FieldKind = .unknown,
                    vault: KeychainVault = KeychainVault()) async -> DictationOutcome {
        let instruction: String
        do {
            instruction = try await transcribeInstruction(recording)
        } catch {
            return .failed(error)
        }
        guard !instruction.isEmpty else { return .empty }
        return await insertSavedItem(asked: instruction, into: field, from: vault, client: GroqClient(config: config))
    }

    /// Command Mode's spoken instruction; the recording is gone once heard.
    func transcribeInstruction(_ recording: Recording) async throws -> String {
        defer { recording.removeFile() }
        return try await transcribeAndScreen(recording: recording, client: GroqClient(config: config)).text
    }

    /// Pastes a rewrite over the selection in the selection's own format, so lists and bold
    /// survive in rich editors and in Slack's.
    func deliverReplacement(_ text: String, as format: CommandSelection.Format) async -> DictationOutcome {
        switch format {
        case .plainText:
            return await deliver(text, after: nil, refinerFailure: nil)
        case .html:
            return await deliver(text, html: RichTextBridge.markdownToHTML(text), after: nil, refinerFailure: nil)
        case .slackQuill:
            let pickle = RichTextBridge.encodeWebCustomData([
                ("public.utf8-plain-text", text),
                (RichTextBridge.slackTextyKey, RichTextBridge.markdownToQuillDelta(text)),
            ])
            return await deliver(text, customData: [(RichTextBridge.webCustomDataType, pickle)],
                                 after: nil, refinerFailure: nil)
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
            : PromptBuilder.commandUserMessage(instruction: instruction, selection: thread.selection ?? "")
        return selectionReply(site: site) { model in
            let effort = model == config.commandModel ? config.commandReasoningEffort : nil
            return client.streamChat(provider: provider, system: system, user: user, model: model,
                                     reasoningEffort: effort)
        }
    }

    // MARK: - API Command Mode with MCP

    func runAPICommand(instruction: String, selection: CommandSelection?,
                       catalog: DataCatalog, mcpServers: [String: MCPServerConfig],
                       client: GroqClient? = nil,
                       environment: [String: String] = ProcessInfo.processInfo.environment)
        -> AsyncThrowingStream<CommandReply.Event, Error> {
        let config = self.config
        let apiClient = client ?? GroqClient(config: config)
        return runAPICommandStream(site: selection?.site, mcpServers: mcpServers,
                                   client: apiClient, environment: environment) { hub in
            let system = PromptBuilder.claudeCommandSystemPrompt(
                config: config,
                hasSelection: selection != nil,
                site: selection?.site,
                hasSavedItems: !catalog.isEmpty,
                followingUp: false,
                mcpInstructions: hub.serverInstructions,
                mcpFailures: hub.failures
            )
            let user = PromptBuilder.claudeCommandUserMessage(instruction: instruction,
                                                              selection: selection,
                                                              catalog: catalog)
            return [.system(system), .user(user)]
        }
    }

    func followUpAPICommand(thread: AnswerThread, instruction: String,
                            mcpServers: [String: MCPServerConfig],
                            client: GroqClient? = nil,
                            environment: [String: String] = ProcessInfo.processInfo.environment)
        -> AsyncThrowingStream<CommandReply.Event, Error> {
        let config = self.config
        let apiClient = client ?? GroqClient(config: config)
        return runAPICommandStream(site: .readOnly, mcpServers: mcpServers,
                                   client: apiClient, environment: environment) { hub in
            PromptBuilder.apiCommandFollowUpMessages(
                config: config,
                thread: thread,
                instruction: instruction,
                mcpInstructions: hub.serverInstructions,
                mcpFailures: hub.failures
            )
        }
    }

    private func runAPICommandStream(
        site: SelectionSite?,
        mcpServers: [String: MCPServerConfig],
        client: GroqClient,
        environment: [String: String],
        buildMessages: @escaping @Sendable (MCPHub) -> [GroqClient.ChatMessage]
    ) -> AsyncThrowingStream<CommandReply.Event, Error> {
        let provider = config.commandProvider
        let primaryModel = config.commandModel
        let primaryEffort = config.commandReasoningEffort
        return AsyncThrowingStream { continuation in
            let task = Task {
                let hub = await MCPHub.connect(servers: mcpServers, environment: environment)
                defer {
                    Task.detached { await hub.closeAll() }
                }
                do {
                    try Task.checkCancellation()
                    let messages = buildMessages(hub)
                    let tools = hub.tools.map(GroqClient.ToolDefinition.init(boundTool:))
                    let replyStream = self.apiCommandReply(site: site) { model in
                        let effort = model == primaryModel ? primaryEffort : nil
                        return client.streamChatWithTools(
                            provider: provider,
                            model: model,
                            messages: messages,
                            tools: tools,
                            reasoningEffort: effort
                        ) { call in
                            await hub.callTool(wireName: call.name, argumentsJSON: call.arguments)
                        }
                    }
                    for try await event in replyStream {
                        continuation.yield(event)
                    }
                    await hub.closeAll()
                    continuation.finish()
                } catch is CancellationError {
                    await hub.closeAll()
                    continuation.finish()
                } catch {
                    await hub.closeAll()
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Pipes `GroqClient.ChatStreamEvent`s through `CommandReply.Parser`, with Groq 429
    /// fallback before the first event arrives. Transport-agnostic for tests.
    func apiCommandReply(
        site: SelectionSite?,
        chat: @escaping @Sendable (String) -> AsyncThrowingStream<GroqClient.ChatStreamEvent, Error>
    ) -> AsyncThrowingStream<CommandReply.Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var (first, rest) = try await withFallback(provider: config.commandProvider,
                                                               model: config.commandModel) { model in
                        var iterator = chat(model).makeAsyncIterator()
                        return (try await iterator.next(), iterator)
                    }
                    var parser = CommandReply.Parser(site: site)
                    var emittedAny = false
                    func send(_ parsed: [CommandReply.Event]) {
                        for event in parsed {
                            if case .mode = event { emittedAny = true }
                            continuation.yield(event)
                        }
                    }
                    while let event = first {
                        switch event {
                        case .toolStarted:
                            parser.resetForNewTurn()
                        case .textDelta(let delta):
                            send(parser.feed(delta))
                        case .turnEnded:
                            send(parser.commitTurn())
                        }
                        first = try await rest.next()
                    }
                    send(parser.finish())
                    guard emittedAny else { throw EmptyRefinement() }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Claude Code Command Mode

    func runClaudeCommand(instruction: String, selection: CommandSelection?,
                          catalog: DataCatalog) -> AsyncThrowingStream<CommandReply.Event, Error> {
        let system = PromptBuilder.claudeCommandSystemPrompt(
            config: config,
            hasSelection: selection != nil,
            site: selection?.site,
            hasSavedItems: !catalog.isEmpty,
            followingUp: false
        )
        let prompt = PromptBuilder.claudeCommandUserMessage(instruction: instruction,
                                                            selection: selection,
                                                            catalog: catalog)
        let client = ClaudeCodeClient(config: config)
        return claudeReply(site: selection?.site,
                           events: client.streamCommand(system: system, prompt: prompt,
                                                        model: config.commandModel,
                                                        resumeSessionID: nil,
                                                        reasoningEffort: config.commandReasoningEffort))
    }

    func followUpClaudeCommand(sessionID: String,
                               instruction: String) -> AsyncThrowingStream<CommandReply.Event, Error> {
        let prompt = PromptBuilder.claudeFollowUpUserMessage(instruction: instruction)
        let client = ClaudeCodeClient(config: config)
        return claudeReply(site: .readOnly,
                           events: client.streamCommand(system: nil, prompt: prompt,
                                                        model: config.commandModel,
                                                        resumeSessionID: sessionID,
                                                        reasoningEffort: config.commandReasoningEffort))
    }

    /// Pipes `ClaudeStreamEvent`s through `CommandReply.Parser`. Purely transport-agnostic for tests.
    func claudeReply(site: SelectionSite?,
                     events: AsyncThrowingStream<ClaudeStreamEvent, Error>)
        -> AsyncThrowingStream<CommandReply.Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var parser = CommandReply.Parser(site: site)
                    var emittedAny = false
                    func send(_ parsed: [CommandReply.Event]) {
                        for event in parsed {
                            if case .mode = event { emittedAny = true }
                            continuation.yield(event)
                        }
                    }
                    for try await event in events {
                        switch event {
                        case .sessionID(let sid):
                            continuation.yield(.sessionID(sid))
                        case .toolStarted:
                            parser.resetForNewTurn()
                        case .textDelta(let delta):
                            send(parser.feed(delta))
                        case .turnEnded(let stopReason):
                            if stopReason == "end_turn" {
                                send(parser.commitTurn())
                            }
                        case .result(let text, let sid, let isError):
                            if isError {
                                throw ClaudeCodeError.classifyFailure(exitCode: 1, message: text)
                            }
                            if let sid, !sid.isEmpty {
                                continuation.yield(.sessionID(sid))
                            }
                            if !parser.hasTextOrMode, !text.isEmpty {
                                send(parser.feed(text))
                            }
                        }
                    }
                    send(parser.finish())
                    guard emittedAny else { throw EmptyRefinement() }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Pastes a saved datum or snippet from `catalog` locally without ever leaving the Mac.
    func deliverSavedItem(id: String, catalog: DataCatalog, field: FieldKind) async -> DictationOutcome {
        guard let text = catalog.item(withID: id)?.text(for: field) else {
            return .refused("No lo tengo guardado")
        }
        return await MainActor.run {
            switch TextInjector.inject(text, customData: NSPasteboard.concealedMarker) {
            case .pasted: .insertedSavedItem
            case .clipboardFallback: .savedItemOnClipboard
            }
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
                let effort = model == config.commandModel ? config.commandReasoningEffort : nil
                return try await client.pickSavedItem(instruction: instruction, catalog: catalog,
                                                      provider: config.commandProvider, model: model,
                                                      reasoningEffort: effort)
            }
        } catch {
            NSLog("[Susurro] saved item lookup failed: %@", error.localizedDescription)
            return .failed(error)
        }
        switch InsertPrompt.decision(from: reply, catalog: catalog) {
        case .insert(let id):
            return await deliverSavedItem(id: id, catalog: catalog, field: field)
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
