import XCTest
@testable import Susurro

final class ChatStreamTests: XCTestCase {
    func testReadsContentDeltasAndSkipsChunksWithoutContent() async throws {
        let stream = """
        data: {"id":"1","object":"chat.completion.chunk","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}]}

        data: {"id":"1","choices":[{"index":0,"delta":{"content":"Hola"},"finish_reason":null}]}

        data: {"id":"1","choices":[{"index":0,"delta":{"content":" mundo"},"finish_reason":null}]}

        data: {"id":"1","choices":[{"index":0,"delta":{"content":null}}]}

        data: {"id":"1","choices":[{"index":0,"delta":{},"finish_reason":"stop"}],"x_groq":{"usage":{}}}

        data: {"id":"1","choices":[],"usage":{"total_tokens":9}}

        data: [DONE]

        """
        let deltas = try await read(stream)
        XCTAssertEqual(deltas, ["Hola", " mundo"])
    }

    func testIgnoresCommentsBlankLinesAndOtherFieldsWithCRLF() async throws {
        let stream = ": OPENROUTER PROCESSING\r\n\r\nevent: message\r\nid: 7\r\n"
            + "data:{\"choices\":[{\"delta\":{\"content\":\"a\"}}]}\r\n\r\n"
            + "data: {\"choices\":[{\"delta\":{\"content\":\"b \"}}]}\r\n\r\n"
            + "data: [DONE]\r\n\r\n"
        let deltas = try await read(stream)
        XCTAssertEqual(deltas, ["a", "b "])
    }

    func testDecodesNonASCIIContentArrivingByteByByte() async throws {
        // JSON may carry U+2028 unescaped: it must not split the line as AsyncSequence.lines does.
        let stream = #"""
        data: {"choices":[{"delta":{"content":"ñandú 👋🏽"}}]}
        data: {"choices":[{"delta":{"content":"\u00f1 \ud83d\udc4b"}}]}

        """# + "data: {\"choices\":[{\"delta\":{\"content\":\"a\u{2028}b\u{85}c\"}}]}\ndata: [DONE]"
        let deltas = try await read(stream)
        XCTAssertEqual(deltas, ["ñandú 👋🏽", "ñ 👋", "a\u{2028}b\u{85}c"])
    }

    func testStopsReadingAtDone() async throws {
        let stream = "data: {\"choices\":[{\"delta\":{\"content\":\"a\"}}]}\ndata: [DONE]\ndata: not json\n"
        let deltas = try await read(stream)
        XCTAssertEqual(deltas, ["a"])
    }

    func testStreamCutBeforeDoneFailsAfterDeliveringWhatArrived() async {
        await assertRead("data: {\"choices\":[{\"delta\":{\"content\":\"a\"}}]}\n",
                         throws: .badResponse(.groq), after: ["a"])
        await assertRead("data: {\"choices\":[{\"delta\":{\"content\":\"a\"}}]}\ndata: {\"choi",
                         throws: .badResponse(.groq), after: ["a"])
        await assertRead("", throws: .badResponse(.groq), after: [])
    }

    func testErrorChunkMidStreamFailsWithItsMessage() async {
        let openRouter = """
        data: {"choices":[{"delta":{"content":"Ho"}}]}
        data: {"id":"cmpl-abc123","object":"chat.completion.chunk","error":{"code":502,"message":"Provider disconnected unexpectedly"},"choices":[{"index":0,"delta":{"content":""},"finish_reason":"error"}]}
        data: [DONE]

        """
        await assertRead(openRouter, provider: .openRouter,
                         throws: .streamFailed(.openRouter, "Provider disconnected unexpectedly"), after: ["Ho"])
        await assertRead("data: {\"error\":{\"message\":\"Over capacity\",\"type\":\"internal_server_error\"}}\n",
                         throws: .streamFailed(.groq, "Over capacity"), after: [])
    }

    func testMalformedDataFails() async {
        await assertRead("data: {\"choices\":\n", throws: .badResponse(.groq), after: [])
    }

    func testNon2xxStatusFailsWithItsBodyBeforeReadingAnyEvent() async {
        let body = #"{"error":{"message":"Rate limit reached ... tokens per day (TPD)"}}"#
        await assertRead(body, status: 429, throws: .http(.groq, 429, body), after: [])
        await assertRead("", provider: .openRouter, status: 402, throws: .http(.openRouter, 402, ""), after: [])
    }

    func testStreamingChatRequestAsksForAStream() throws {
        var config = Config.load()
        config.groqApiKey = "gsk_test_key"
        let client = GroqClient(config: config)

        let streaming = try client.makeChatRequest(provider: .groq, model: "m", system: "s", user: "u", stream: true)
        let plain = try client.makeChatRequest(provider: .groq, model: "m", system: "s", user: "u")

        XCTAssertEqual(try body(of: streaming)["stream"] as? Bool, true)
        XCTAssertEqual(try body(of: plain)["stream"] as? Bool, false)
        XCTAssertEqual(streaming.url, plain.url)
        XCTAssertEqual(streaming.value(forHTTPHeaderField: "Authorization"), "Bearer gsk_test_key")
    }

    // MARK: - Helpers

    private func read(_ raw: String, provider: LLMProvider = .groq, status: Int = 200) async throws -> [String] {
        var deltas: [String] = []
        let response = HTTPURLResponse(url: URL(string: provider.baseURL)!, statusCode: status,
                                       httpVersion: nil, headerFields: nil)!
        // One element per byte, like URLSession.AsyncBytes: multibyte characters arrive split.
        let bytes = AsyncStream<UInt8> { continuation in
            raw.utf8.forEach { continuation.yield($0) }
            continuation.finish()
        }
        do {
            try await GroqClient.readChatStream(bytes, response: response, provider: provider) { deltas.append($0) }
        } catch {
            throw ReadFailure(error: error, deltas: deltas)
        }
        return deltas
    }

    private struct ReadFailure: Error {
        let error: Error
        let deltas: [String]
    }

    private func assertRead(_ raw: String, provider: LLMProvider = .groq, status: Int = 200,
                            throws expected: GroqClient.ClientError, after delivered: [String],
                            file: StaticString = #filePath, line: UInt = #line) async {
        do {
            let deltas = try await read(raw, provider: provider, status: status)
            XCTFail("expected \(expected), read \(deltas)", file: file, line: line)
        } catch let failure as ReadFailure {
            XCTAssertEqual(failure.error as? GroqClient.ClientError, expected, file: file, line: line)
            XCTAssertEqual(failure.deltas, delivered, file: file, line: line)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: line)
        }
    }

    private func body(of request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
    }
}
