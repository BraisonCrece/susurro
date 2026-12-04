import Foundation

/// OpenAI-compatible client:
/// 1. Whisper Large v3 on Groq for transcription.
/// 2. Chat completions on Groq or OpenRouter for dictation cleanup and command mode.
struct GroqClient {
    enum ClientError: LocalizedError, Equatable {
        case missingApiKey(LLMProvider)
        case http(LLMProvider, Int, String)
        case badResponse(LLMProvider)

        var errorDescription: String? {
            switch self {
            case let .missingApiKey(provider): return "Falta la API key de \(provider.displayName)"
            case let .http(provider, code, body): return "\(provider.displayName) HTTP \(code): \(body)"
            case let .badResponse(provider): return "Unexpected response from \(provider.displayName)"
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

    func cleanup(transcript: String, provider: LLMProvider = .groq, model: String, context: String?,
                 technical: Bool, layout: TextLayout, detectedLanguage: String?) async throws -> String {
        try await chat(
            provider: provider,
            system: PromptBuilder.systemPrompt(config: config, context: context,
                                               technical: technical, layout: layout,
                                               detectedLanguage: detectedLanguage),
            // Bare transcripts that read like requests ("escríbeme un resumen…") get
            // executed by the model instead of transcribed; the tags mark them as data.
            user: "<transcript>\n\(transcript)\n</transcript>",
            model: model
        )
    }

    func transform(selection: String, instruction: String, provider: LLMProvider = .groq,
                   model: String) async throws -> String {
        try await chat(
            provider: provider,
            system: PromptBuilder.commandSystemPrompt(config: config),
            user: PromptBuilder.commandUserMessage(instruction: instruction, selection: selection),
            model: model
        )
    }

    func pickSavedItem(instruction: String, catalog: DataCatalog, provider: LLMProvider = .groq,
                       model: String) async throws -> String {
        try await chat(
            provider: provider,
            system: InsertPrompt.system,
            user: InsertPrompt.user(instruction: instruction, catalog: catalog),
            model: model
        )
    }

    func makeChatRequest(provider: LLMProvider, model: String, system: String, user: String) throws -> URLRequest {
        var request = try makeRequest(provider: provider, path: "chat/completions", contentType: "application/json")
        request.httpBody = try JSONEncoder().encode(ChatRequest(
            model: model,
            temperature: 0,
            messages: [
                .init(role: "system", content: system),
                .init(role: "user", content: user),
            ]
        ))
        return request
    }

    private func chat(provider: LLMProvider, system: String, user: String, model: String) async throws -> String {
        let request = try makeChatRequest(provider: provider, model: model, system: system, user: user)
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

        let model: String
        let temperature: Double
        let messages: [Message]
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable { let message: Message }
        struct Message: Decodable { let content: String }

        let choices: [Choice]
    }

    // MARK: - Plumbing

    private func makeRequest(provider: LLMProvider, path: String, contentType: String) throws -> URLRequest {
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
