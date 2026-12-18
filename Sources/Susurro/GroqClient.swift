import Foundation

/// OpenAI-compatible client:
/// 1. Whisper Large v3 on Groq for transcription.
/// 2. Chat completions on Groq or OpenRouter for dictation cleanup and command mode.
/// 3. Speech on OpenRouter, for the pronunciations Command Mode plays.
struct GroqClient {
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

    let config: Config
    private let session = URLSession.shared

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

    func makeChatRequest(provider: LLMProvider, model: String, system: String, user: String,
                         stream: Bool = false, reasoningEffort: ReasoningEffort? = nil) throws -> URLRequest {
        var request = try makeRequest(provider: provider, path: "chat/completions", contentType: "application/json")
        let openRouterReasoning = provider == .openRouter
            ? reasoningEffort.map { ChatRequest.Reasoning(effort: $0.rawValue) }
            : nil
        let groqReasoningEffort = provider == .groq ? reasoningEffort?.rawValue : nil
        request.httpBody = try JSONEncoder().encode(ChatRequest(
            model: model,
            temperature: 0,
            stream: stream,
            messages: [
                .init(role: "system", content: system),
                .init(role: "user", content: user),
            ],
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
        struct Message: Encodable {
            let role: String
            let content: String
        }
        struct Reasoning: Encodable {
            let effort: String
        }

        let model: String
        let temperature: Double
        let stream: Bool
        let messages: [Message]
        let reasoning: Reasoning?
        let reasoningEffort: String?

        private enum CodingKeys: String, CodingKey {
            case model, temperature, stream, messages, reasoning
            case reasoningEffort = "reasoning_effort"
        }
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable { let message: Message }
        struct Message: Decodable { let content: String }

        let choices: [Choice]
    }

    private struct ChatChunk: Decodable {
        struct Choice: Decodable { let delta: Delta? }
        struct Delta: Decodable { let content: String? }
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
        guard let http = response as? HTTPURLResponse else { throw ClientError.badResponse(provider) }
        guard (200..<300).contains(http.statusCode) else {
            var body = Data()
            for try await byte in bytes { body.append(byte) }
            throw ClientError.http(provider, http.statusCode, String(decoding: body, as: UTF8.self))
        }
        // Lines split at LF only, as SSE does, and decode whole: a multibyte character cut
        // between reads stays intact, and AsyncSequence.lines would also split at the U+2028
        // that JSON may carry unescaped.
        var line: [UInt8] = []
        for try await byte in bytes {
            guard byte == UInt8(ascii: "\n") else {
                line.append(byte)
                continue
            }
            if try readChatStreamLine(line, provider: provider, yield: yield) { return }
            line.removeAll(keepingCapacity: true)
        }
        // A stream cut before [DONE] may have lost the end of the reply.
        guard try readChatStreamLine(line, provider: provider, yield: yield) else {
            throw ClientError.badResponse(provider)
        }
    }

    /// True at `data: [DONE]`, the end of the reply.
    private static func readChatStreamLine(_ bytes: [UInt8], provider: LLMProvider,
                                           yield: (String) -> Void) throws -> Bool {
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
        if let content = chunk.choices?.first?.delta?.content, !content.isEmpty {
            yield(content)
        }
        return false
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
