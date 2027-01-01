import Foundation

/// OpenAI-compatible client:
/// 1. Whisper Large v3 on Groq for transcription.
/// 2. Chat completions on Groq or OpenRouter for dictation cleanup and command mode (with optional MCP tool calling).
/// 3. Speech on OpenRouter, for the pronunciations Command Mode plays.
struct GroqClient: Sendable {
    enum ClientError: LocalizedError, Equatable {
        case missingApiKey(LLMProvider)
        case http(LLMProvider, Int, String)
        case badResponse(LLMProvider)
        /// The provider reported an error inside a stream that had already answered 200.
        case streamFailed(LLMProvider, String)

        var errorDescription: String? {
            switch self {
            case let .missingApiKey(provider): return "Falta la API key de \(provider.displayName)"
            case let .http(provider, code, body): return "\(provider.displayName) HTTP \(code): \(body)"
            case let .badResponse(provider): return "Unexpected response from \(provider.displayName)"
            case let .streamFailed(provider, message): return "\(provider.displayName) cortó la respuesta: \(message)"
            }
        }
    }

    struct ToolDefinition: Equatable, Sendable, Encodable {
        let name: String
        let description: String
        let parameters: JSONValue

        init(name: String, description: String, parameters: JSONValue) {
            self.name = name
            self.description = description
            self.parameters = parameters
        }

        init(boundTool: MCPHub.BoundTool) {
            self.name = boundTool.wireName
            self.description = boundTool.tool.description
            self.parameters = JSONValue.sanitizeToolSchema(boundTool.tool.inputSchema)
        }

        private struct FunctionBody: Encodable {
            let name: String
            let description: String
            let parameters: JSONValue
        }

        private enum CodingKeys: String, CodingKey {
            case type, function
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode("function", forKey: .type)
            try container.encode(FunctionBody(name: name, description: description, parameters: parameters),
                                 forKey: .function)
        }
    }

    struct ToolCall: Equatable, Sendable, Encodable {
        let id: String
        let name: String
        let arguments: String

        private struct FunctionCall: Encodable {
            let name: String
            let arguments: String
        }

        private enum CodingKeys: String, CodingKey {
            case id, type, function
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode("function", forKey: .type)
            try container.encode(FunctionCall(name: name, arguments: arguments), forKey: .function)
        }
    }

    struct ChatMessage: Equatable, Sendable, Encodable {
        let role: String
        let content: String?
        let toolCalls: [ToolCall]?
        let toolCallID: String?
        let name: String?
        let reasoningDetails: [JSONValue]?

        static func system(_ text: String) -> ChatMessage {
            ChatMessage(role: "system", content: text, toolCalls: nil, toolCallID: nil, name: nil,
                        reasoningDetails: nil)
        }

        static func user(_ text: String) -> ChatMessage {
            ChatMessage(role: "user", content: text, toolCalls: nil, toolCallID: nil, name: nil,
                        reasoningDetails: nil)
        }

        static func assistant(_ text: String?, toolCalls: [ToolCall]? = nil,
                              reasoningDetails: [JSONValue]? = nil) -> ChatMessage {
            let cleanCalls = (toolCalls?.isEmpty == false) ? toolCalls : nil
            let cleanReasoning = (reasoningDetails?.isEmpty == false) ? reasoningDetails : nil
            return ChatMessage(role: "assistant", content: text, toolCalls: cleanCalls, toolCallID: nil,
                               name: nil, reasoningDetails: cleanReasoning)
        }

        static func tool(callID: String, name: String, content: String) -> ChatMessage {
            ChatMessage(role: "tool", content: content, toolCalls: nil, toolCallID: callID, name: name,
                        reasoningDetails: nil)
        }

        private enum CodingKeys: String, CodingKey {
            case role, content, name
            case toolCalls = "tool_calls"
            case toolCallID = "tool_call_id"
            case reasoningDetails = "reasoning_details"
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(role, forKey: .role)
            if let content {
                try container.encode(content, forKey: .content)
            } else if role == "assistant", toolCalls != nil {
                try container.encodeNil(forKey: .content)
            } else {
                try container.encode("", forKey: .content)
            }
            if let toolCalls, !toolCalls.isEmpty {
                try container.encode(toolCalls, forKey: .toolCalls)
            }
            if let toolCallID {
                try container.encode(toolCallID, forKey: .toolCallID)
            }
            if let name {
                try container.encode(name, forKey: .name)
            }
            if let reasoningDetails, !reasoningDetails.isEmpty {
                try container.encode(reasoningDetails, forKey: .reasoningDetails)
            }
        }
    }

    enum ChatStreamEvent: Equatable, Sendable {
        case textDelta(String)
        case toolStarted(name: String)
        case turnEnded
    }

    struct StreamedTurn: Equatable, Sendable {
        let text: String
        let toolCalls: [ToolCall]
        let reasoningDetails: [JSONValue]
        let finishReason: String?
    }

    let config: Config
    private let session: URLSession

    init(config: Config, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    struct Transcription {
        struct Segment: Equatable {
            let text: String
            let noSpeechProbability: Double?
            let averageLogProbability: Double?
        }

        let text: String
        /// Language Whisper reports for the transcript, as an English name ("Spanish").
        let language: String?
        let segments: [Segment]
    }

    func transcribe(fileURL: URL) async throws -> Transcription {
        let boundary = "Boundary-\(UUID().uuidString)"
        var request = try makeRequest(provider: .groq,
                                      path: "audio/transcriptions",
                                      contentType: "multipart/form-data; boundary=\(boundary)")

        var body = Data()
        let audio = try Data(contentsOf: fileURL)
        body.appendString("--\(boundary)\r\n")
        body.appendString("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n")
        body.appendString("Content-Type: audio/wav\r\n\r\n")
        body.append(audio)
        body.appendString("\r\n")
        appendField("model", config.transcriptionModel, to: &body, boundary: boundary)
        // verbose_json carries the detected language, which the refiner needs to normalize
        // misdetections when several languages are configured, and the per-segment speech
        // probabilities the hallucination guard reads.
        appendField("response_format", "verbose_json", to: &body, boundary: boundary)
        if config.languages.count == 1, let only = config.languages.first {
            appendField("language", only, to: &body, boundary: boundary)
        }
        if !config.enforcedVocabulary.isEmpty {
            // Whisper biases its decoding toward vocabulary present in the prompt field,
            // which caps at ~224 tokens. Budget by whole terms — a term cut in half would
            // bias toward the wrong spelling.
            var vocabulary = ""
            for term in config.enforcedVocabulary {
                let candidate = vocabulary.isEmpty ? term : "\(vocabulary), \(term)"
                guard candidate.count <= 600 else { break }
                vocabulary = candidate
            }
            appendField("prompt", vocabulary, to: &body, boundary: boundary)
        }
        body.appendString("--\(boundary)--\r\n")
        request.httpBody = body

        return try await Transcription(verboseJSON: send(request, provider: .groq))
    }

    func cleanup(transcript: String, provider: LLMProvider = .groq, model: String,
                 reasoningEffort: ReasoningEffort? = nil, context: String?,
                 technical: Bool, layout: TextLayout, detectedLanguage: String?) async throws -> String {
        try await chat(
            provider: provider,
            system: PromptBuilder.systemPrompt(config: config, context: context,
                                               technical: technical, layout: layout,
                                               detectedLanguage: detectedLanguage),
            // Bare transcripts that read like requests ("escríbeme un resumen…") get
            // executed by the model instead of transcribed; the tags mark them as data.
            user: "<transcript>\n\(transcript)\n</transcript>",
            model: model,
            reasoningEffort: reasoningEffort
        )
    }

    func pickSavedItem(instruction: String, catalog: DataCatalog, provider: LLMProvider = .groq,
                       model: String, reasoningEffort: ReasoningEffort? = nil) async throws -> String {
        try await chat(
            provider: provider,
            system: InsertPrompt.system,
            user: InsertPrompt.user(instruction: instruction, catalog: catalog),
            model: model,
            reasoningEffort: reasoningEffort
        )
    }

    /// The reply's text as the model writes it. Cancelling the task that iterates the stream
    /// cancels the request.
    func streamChat(provider: LLMProvider, system: String, user: String,
                    model: String, reasoningEffort: ReasoningEffort? = nil) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = try makeChatRequest(provider: provider, model: model, system: system,
                                                      user: user, stream: true, reasoningEffort: reasoningEffort)
                    let (bytes, response) = try await session.bytes(for: request)
                    try await Self.readChatStream(bytes, response: response, provider: provider) {
                        continuation.yield($0)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Runs a streaming chat completion with an OpenAI-compatible tool-calling loop. Each turn
    /// streams text deltas as they arrive; if the model invokes tools, executes them via
    /// `executeTool`, preserves `reasoning_details` (required by Gemini on OpenRouter), and
    /// loops until a final non-tool reply or `maxTurns` is reached.
    func streamChatWithTools(
        provider: LLMProvider,
        model: String,
        messages: [ChatMessage],
        tools: [ToolDefinition],
        reasoningEffort: ReasoningEffort? = nil,
        maxTurns: Int = 10,
        executeTool: @escaping @Sendable (ToolCall) async -> String
    ) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var conversation = messages
                    for _ in 0..<max(1, maxTurns) {
                        try Task.checkCancellation()
                        let request = try makeChatRequest(provider: provider, model: model,
                                                          messages: conversation, tools: tools,
                                                          stream: true, reasoningEffort: reasoningEffort)
                        let (bytes, response) = try await session.bytes(for: request)
                        let turn = try await Self.readChatToolStream(bytes, response: response,
                                                                     provider: provider) { event in
                            continuation.yield(event)
                        }
                        if turn.toolCalls.isEmpty {
                            continuation.yield(.turnEnded)
                            continuation.finish()
                            return
                        }
                        conversation.append(.assistant(
                            turn.text.isEmpty ? nil : turn.text,
                            toolCalls: turn.toolCalls,
                            reasoningDetails: turn.reasoningDetails
                        ))
                        for call in turn.toolCalls {
                            try Task.checkCancellation()
                            let result = await executeTool(call)
                            conversation.append(.tool(callID: call.id, name: call.name, content: result))
                        }
                    }

                    // Safety cap reached: give the model one final turn without tools to answer.
                    try Task.checkCancellation()
                    let finalRequest = try makeChatRequest(provider: provider, model: model,
                                                           messages: conversation, tools: [],
                                                           stream: true, reasoningEffort: reasoningEffort)
                    let (bytes, response) = try await session.bytes(for: finalRequest)
                    _ = try await Self.readChatToolStream(bytes, response: response, provider: provider) { event in
                        continuation.yield(event)
                    }
                    continuation.yield(.turnEnded)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func makeChatRequest(provider: LLMProvider, model: String, system: String, user: String,
                         stream: Bool = false, reasoningEffort: ReasoningEffort? = nil) throws -> URLRequest {
        try makeChatRequest(
            provider: provider,
            model: model,
            messages: [.system(system), .user(user)],
            tools: [],
            stream: stream,
            reasoningEffort: reasoningEffort
        )
    }

    func makeChatRequest(provider: LLMProvider, model: String, messages: [ChatMessage],
                         tools: [ToolDefinition] = [], stream: Bool = false,
                         reasoningEffort: ReasoningEffort? = nil) throws -> URLRequest {
        var request = try makeRequest(provider: provider, path: "chat/completions", contentType: "application/json")
        let openRouterReasoning = provider == .openRouter
            ? reasoningEffort.map { ChatRequest.Reasoning(effort: $0.rawValue) }
            : nil
        let groqReasoningEffort = provider == .groq ? reasoningEffort?.rawValue : nil
        request.httpBody = try JSONEncoder().encode(ChatRequest(
            model: model,
            temperature: 0,
            stream: stream,
            messages: messages,
            tools: tools.isEmpty ? nil : tools,
            reasoning: openRouterReasoning,
            reasoningEffort: groqReasoningEffort
        ))
        return request
    }

    func speech(text: String, instructions: String, model: String, voice: String) async throws -> Data {
        try await send(makeSpeechRequest(text: text, instructions: instructions, model: model, voice: voice),
                       provider: .openRouter)
    }

    func makeSpeechRequest(text: String, instructions: String, model: String, voice: String) throws -> URLRequest {
        var request = try makeRequest(provider: .openRouter, path: "audio/speech", contentType: "application/json")
        request.timeoutInterval = Self.speechTimeout
        request.httpBody = try JSONEncoder().encode(SpeechRequest(model: model, input: text, voice: voice,
                                                                  responseFormat: "wav", instructions: instructions))
        return request
    }

    private static let speechTimeout: TimeInterval = 30

    private struct SpeechRequest: Encodable {
        let model: String
        let input: String
        let voice: String
        let responseFormat: String
        let instructions: String

        private enum CodingKeys: String, CodingKey {
            case model, input, voice, instructions
            case responseFormat = "response_format"
        }
    }

    private func chat(provider: LLMProvider, system: String, user: String, model: String,
                      reasoningEffort: ReasoningEffort? = nil) async throws -> String {
        let request = try makeChatRequest(provider: provider, model: model, system: system, user: user,
                                          reasoningEffort: reasoningEffort)
        let data = try await send(request, provider: provider)
        guard let reply = try? JSONDecoder().decode(ChatResponse.self, from: data),
              let content = reply.choices.first?.message.content
        else { throw ClientError.badResponse(provider) }
        return content
    }

    // MARK: - Wire types

    private struct TranscriptionResponse: Decodable {
        struct Segment: Decodable {
            let text: String
            let noSpeechProb: Double?
            let avgLogprob: Double?

            var transcriptionSegment: Transcription.Segment {
                .init(text: text, noSpeechProbability: noSpeechProb, averageLogProbability: avgLogprob)
            }
        }

        let text: String
        let language: String?
        let segments: [Segment]

        private enum CodingKeys: CodingKey { case text, language, segments }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            text = try container.decode(String.self, forKey: .text)
            language = try container.decodeIfPresent(String.self, forKey: .language)
            segments = (try? container.decodeIfPresent([Segment].self, forKey: .segments)) ?? []
        }

        var transcription: Transcription {
            Transcription(text: text, language: language, segments: segments.map(\.transcriptionSegment))
        }
    }

    private struct ChatRequest: Encodable {
        struct Reasoning: Encodable {
            let effort: String
        }

        let model: String
        let temperature: Double
        let stream: Bool
        let messages: [ChatMessage]
        let tools: [ToolDefinition]?
        let reasoning: Reasoning?
        let reasoningEffort: String?

        private enum CodingKeys: String, CodingKey {
            case model, temperature, stream, messages, tools, reasoning
            case reasoningEffort = "reasoning_effort"
        }
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable { let message: Message }
        struct Message: Decodable { let content: String }

        let choices: [Choice]
    }

    private struct ChatChunk: Decodable {
        struct Choice: Decodable {
            let delta: Delta?
            let finishReason: String?

            private enum CodingKeys: String, CodingKey {
                case delta
                case finishReason = "finish_reason"
            }
        }
        struct Delta: Decodable {
            let content: String?
            let toolCalls: [ToolCallDelta]?
            let reasoningDetails: [JSONValue]?

            private enum CodingKeys: String, CodingKey {
                case content
                case toolCalls = "tool_calls"
                case reasoningDetails = "reasoning_details"
            }
        }
        struct ToolCallDelta: Decodable {
            struct FunctionDelta: Decodable {
                let name: String?
                let arguments: String?
            }

            let index: Int?
            let id: String?
            let function: FunctionDelta?
        }
        struct Failure: Decodable { let message: String? }

        let choices: [Choice]?
        let error: Failure?
    }

    // MARK: - Streaming

    /// Reads a chat completions response streamed as Server-Sent Events, handing each text
    /// delta to `yield`. Apart from the transport so tests can feed it bytes.
    static func readChatStream<Bytes: AsyncSequence>(_ bytes: Bytes, response: URLResponse, provider: LLMProvider,
                                                     yield: (String) -> Void) async throws
        where Bytes.Element == UInt8 {
        _ = try await readChatToolStream(bytes, response: response, provider: provider) { event in
            if case .textDelta(let text) = event { yield(text) }
        }
    }

    /// Reads a streamed chat completion turn supporting text deltas, incremental `tool_calls`,
    /// and OpenRouter `reasoning_details` (including Gemini `thought_signature` blocks).
    static func readChatToolStream<Bytes: AsyncSequence>(_ bytes: Bytes, response: URLResponse, provider: LLMProvider,
                                                         yield: (ChatStreamEvent) -> Void) async throws -> StreamedTurn
        where Bytes.Element == UInt8 {
        guard let http = response as? HTTPURLResponse else { throw ClientError.badResponse(provider) }
        guard (200..<300).contains(http.statusCode) else {
            var body = Data()
            for try await byte in bytes { body.append(byte) }
            throw ClientError.http(provider, http.statusCode, String(decoding: body, as: UTF8.self))
        }
        // Lines split at LF only, as SSE does, and decode whole: a multibyte character cut
        // between reads stays intact, and AsyncSequence.lines would also split at the U+2028
        // that JSON may carry unescaped.
        var accumulator = StreamTurnAccumulator()
        var line: [UInt8] = []
        for try await byte in bytes {
            guard byte == UInt8(ascii: "\n") else {
                line.append(byte)
                continue
            }
            if try readChatStreamLine(line, provider: provider, accumulator: &accumulator, yield: yield) {
                return accumulator.finish()
            }
            line.removeAll(keepingCapacity: true)
        }
        // A stream cut before [DONE] may have lost the end of the reply.
        guard try readChatStreamLine(line, provider: provider, accumulator: &accumulator, yield: yield) else {
            throw ClientError.badResponse(provider)
        }
        return accumulator.finish()
    }

    /// True at `data: [DONE]`, the end of the reply.
    private static func readChatStreamLine(_ bytes: [UInt8], provider: LLMProvider,
                                           accumulator: inout StreamTurnAccumulator,
                                           yield: (ChatStreamEvent) -> Void) throws -> Bool {
        let line = String(decoding: bytes.last == UInt8(ascii: "\r") ? bytes.dropLast() : bytes[...], as: UTF8.self)
        // Blank lines, ":" keep-alive comments and other fields carry no data. Every data line
        // holds a whole JSON chunk in OpenAI-compatible streams.
        guard line.hasPrefix("data:") else { return false }
        var payload = line.dropFirst("data:".count)
        if payload.hasPrefix(" ") { payload = payload.dropFirst() }
        if payload == "[DONE]" { return true }
        guard let chunk = try? JSONDecoder().decode(ChatChunk.self, from: Data(payload.utf8)) else {
            throw ClientError.badResponse(provider)
        }
        if let error = chunk.error {
            throw ClientError.streamFailed(provider, error.message ?? String(payload))
        }
        if let choice = chunk.choices?.first {
            accumulator.consume(choice, yield: yield)
        }
        return false
    }

    private struct StreamTurnAccumulator {
        private struct PendingToolCall {
            var id = ""
            var name = ""
            var arguments = ""
        }

        private var text = ""
        private var toolCalls: [Int: PendingToolCall] = [:]
        private var announcedTools = Set<Int>()
        private var reasoningDetails: [JSONValue] = []
        private var finishReason: String?

        mutating func consume(_ choice: ChatChunk.Choice, yield: (ChatStreamEvent) -> Void) {
            if let reason = choice.finishReason, !reason.isEmpty {
                finishReason = reason
            }
            guard let delta = choice.delta else { return }
            if let reasoning = delta.reasoningDetails, !reasoning.isEmpty {
                Self.mergeReasoningDetails(into: &reasoningDetails, incoming: reasoning)
            }
            if let content = delta.content, !content.isEmpty {
                text += content
                yield(.textDelta(content))
            }
            for tc in delta.toolCalls ?? [] {
                let idx = tc.index ?? (
                    (tc.id?.isEmpty == false)
                        ? ((toolCalls.keys.max() ?? -1) + 1)
                        : (toolCalls.keys.max() ?? 0)
                )
                var entry = toolCalls[idx] ?? PendingToolCall()
                if let id = tc.id, !id.isEmpty { entry.id = id }
                if let name = tc.function?.name, !name.isEmpty { entry.name += name }
                if let args = tc.function?.arguments, !args.isEmpty { entry.arguments += args }
                toolCalls[idx] = entry
                if announcedTools.insert(idx).inserted {
                    yield(.toolStarted(name: entry.name))
                }
            }
        }

        func finish() -> StreamedTurn {
            let calls = toolCalls.keys.sorted().map { idx -> ToolCall in
                let entry = toolCalls[idx]!
                let id = entry.id.isEmpty ? "call_\(idx)" : entry.id
                let trimmedArgs = entry.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                return ToolCall(id: id, name: entry.name, arguments: trimmedArgs.isEmpty ? "{}" : entry.arguments)
            }
            let orderedReasoning = reasoningDetails.enumerated()
                .sorted { lhs, rhs in
                    let li = lhs.element["index"]?.intValue ?? Int.max
                    let ri = rhs.element["index"]?.intValue ?? Int.max
                    return li != ri ? li < ri : lhs.offset < rhs.offset
                }
                .map(\.element)
            return StreamedTurn(text: text, toolCalls: calls, reasoningDetails: orderedReasoning,
                                finishReason: finishReason)
        }

        /// Merges OpenRouter `delta.reasoning_details` blocks across chunks without losing
        /// cryptographic `thought_signature` / `reasoning.encrypted` blobs or corrupting indices.
        private static func mergeReasoningDetails(into accumulated: inout [JSONValue], incoming: [JSONValue]) {
            for item in incoming {
                guard case .object(let incomingObj) = item else {
                    accumulated.append(item)
                    continue
                }
                let type = incomingObj["type"]?.stringValue
                let index = incomingObj["index"]?.intValue
                let id = incomingObj["id"]?.stringValue

                if let targetPos = matchIndex(in: accumulated, type: type, index: index, id: id),
                   case .object(var existing) = accumulated[targetPos] {
                    if type == "reasoning.text" {
                        if let deltaText = incomingObj["text"]?.stringValue {
                            existing["text"] = .string((existing["text"]?.stringValue ?? "") + deltaText)
                        }
                        for (k, v) in incomingObj where k != "text" && v != .null {
                            existing[k] = v
                        }
                    } else if type == "reasoning.summary" {
                        if let deltaSummary = incomingObj["summary"]?.stringValue {
                            existing["summary"] = .string((existing["summary"]?.stringValue ?? "") + deltaSummary)
                        }
                        for (k, v) in incomingObj where k != "summary" && v != .null {
                            existing[k] = v
                        }
                    } else {
                        for (k, v) in incomingObj where v != .null {
                            existing[k] = v
                        }
                    }
                    accumulated[targetPos] = .object(existing)
                } else {
                    accumulated.append(item)
                }
            }
        }

        private static func matchIndex(in accumulated: [JSONValue], type: String?,
                                       index: Int?, id: String?) -> Int? {
            if type == "reasoning.encrypted" {
                // Only merge encrypted blocks when both carry the exact same non-empty id and index;
                // separate thought signatures must stay distinct entries.
                guard let id, !id.isEmpty else { return nil }
                return accumulated.lastIndex { entry in
                    entry["type"]?.stringValue == type
                        && entry["id"]?.stringValue == id
                        && entry["index"]?.intValue == index
                }
            }
            if let index {
                return accumulated.lastIndex { entry in
                    guard entry["index"]?.intValue == index, entry["type"]?.stringValue == type else {
                        return false
                    }
                    if let id, let existingID = entry["id"]?.stringValue {
                        return id == existingID
                    }
                    return true
                }
            }
            if (type == "reasoning.text" || type == "reasoning.summary"),
               let last = accumulated.last,
               last["index"] == nil,
               last["type"]?.stringValue == type,
               last["id"]?.stringValue == id {
                return accumulated.count - 1
            }
            return nil
        }
    }

    // MARK: - Plumbing

    private func makeRequest(provider: LLMProvider, path: String, contentType: String) throws -> URLRequest {
        guard provider != .claudeCode else {
            throw ClientError.badResponse(provider)
        }
        guard config.hasKey(for: provider) else {
            throw ClientError.missingApiKey(provider)
        }
        var request = URLRequest(url: URL(string: "\(provider.baseURL)/\(path)")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(config.apiKey(for: provider))", forHTTPHeaderField: "Authorization")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        if provider == .openRouter {
            request.setValue("Susurro", forHTTPHeaderField: "X-Title")
        }
        return request
    }

    private func send(_ request: URLRequest, provider: LLMProvider) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClientError.badResponse(provider) }
        guard (200..<300).contains(http.statusCode) else {
            throw ClientError.http(provider, http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        return data
    }

    private func appendField(_ name: String, _ value: String, to body: inout Data, boundary: String) {
        body.appendString("--\(boundary)\r\n")
        body.appendString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        body.appendString("\(value)\r\n")
    }
}

extension GroqClient.Transcription {
    init(verboseJSON data: Data) throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let response = try? decoder.decode(GroqClient.TranscriptionResponse.self, from: data)
        else { throw GroqClient.ClientError.badResponse(.groq) }
        self = response.transcription
    }
}

private extension Data {
    mutating func appendString(_ s: String) {
        if let d = s.data(using: .utf8) { append(d) }
    }
}
