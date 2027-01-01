import Foundation
import XCTest
@testable import Susurro

final class APICommandModeTests: XCTestCase {
    // MARK: - Streaming tool calls & OpenRouter reasoning_details

    func testReadChatToolStreamAccumulatesParallelToolCallsAndPreservesReasoningDetails() async throws {
        let sse = #"""
        data: {"choices":[{"delta":{"role":"assistant","content":null,"reasoning_details":[{"type":"reasoning.text","index":0,"text":"First "},{"type":"reasoning.encrypted","data":"sig-A"}]},"finish_reason":null}]}

        data: {"choices":[{"delta":{"reasoning_details":[{"type":"reasoning.text","index":0,"text":"step","signature":"anth-sig"}]},"finish_reason":null}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"mcp__mlog__add_task","arguments":"{\"title\":"}}],"reasoning_details":[{"type":"reasoning.encrypted","data":"sig-B"}]},"finish_reason":null}]}

        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"Test\"}"}},{"index":1,"id":"call_2","type":"function","function":{"name":"mcp__mlog__list_projects","arguments":""}}]},"finish_reason":null}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

        data: [DONE]

        """#

        var events: [GroqClient.ChatStreamEvent] = []
        let response = HTTPURLResponse(url: URL(string: LLMProvider.openRouter.baseURL)!, statusCode: 200,
                                       httpVersion: nil, headerFields: nil)!
        let bytes = AsyncStream<UInt8> { continuation in
            sse.utf8.forEach { continuation.yield($0) }
            continuation.finish()
        }
        let turn = try await GroqClient.readChatToolStream(bytes, response: response, provider: .openRouter) {
            events.append($0)
        }

        XCTAssertEqual(events, [
            .toolStarted(name: "mcp__mlog__add_task"),
            .toolStarted(name: "mcp__mlog__list_projects"),
        ])
        XCTAssertEqual(turn.finishReason, "tool_calls")
        XCTAssertEqual(turn.toolCalls, [
            GroqClient.ToolCall(id: "call_1", name: "mcp__mlog__add_task", arguments: #"{"title":"Test"}"#),
            GroqClient.ToolCall(id: "call_2", name: "mcp__mlog__list_projects", arguments: "{}"),
        ])
        XCTAssertEqual(turn.reasoningDetails, [
            .object([
                "type": .string("reasoning.text"),
                "index": .int(0),
                "text": .string("First step"),
                "signature": .string("anth-sig"),
            ]),
            .object([
                "type": .string("reasoning.encrypted"),
                "data": .string("sig-A"),
            ]),
            .object([
                "type": .string("reasoning.encrypted"),
                "data": .string("sig-B"),
            ]),
        ])
    }

    func testStreamChatWithToolsEchoesReasoningDetailsAndHandlesMaxTurnsFallback() async throws {
        var config = Config.load()
        config.openRouterApiKey = "sk-or-test"
        let session = makeStubSession()
        let client = GroqClient(config: config, session: session)

        let capturedRequests = LockedArray<JSONValue>()
        StubAPIURLProtocol.handler = { request in
            let body = try XCTUnwrap(Self.requestBody(request))
            let json = try JSONValue.decode(from: body)
            capturedRequests.append(json)
            let turnNumber = capturedRequests.count
            let sse: String
            if turnNumber == 1 {
                sse = #"""
                data: {"choices":[{"delta":{"content":"Voy a crear la tarea..."},"finish_reason":null}]}
                data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"tc_1","type":"function","function":{"name":"mcp__mlog__add_task","arguments":"{\"title\":\"Demo\"}"}}],"reasoning_details":[{"type":"reasoning.encrypted","data":"gemini-thought-sig-123"}]},"finish_reason":"tool_calls"}]}
                data: [DONE]

                """#
            } else {
                sse = #"""
                data: {"choices":[{"delta":{"content":"DONE\n#151 creada en susurro"},"finish_reason":"stop"}]}
                data: [DONE]

                """#
            }
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "text/event-stream"])!
            return (resp, Data(sse.utf8))
        }
        defer { StubAPIURLProtocol.handler = nil }

        let tool = GroqClient.ToolDefinition(
            name: "mcp__mlog__add_task",
            description: "Add task",
            parameters: .object(["type": .string("object"), "properties": .object(["title": .object(["type": .string("string")])])])
        )
        var events: [GroqClient.ChatStreamEvent] = []
        let stream = client.streamChatWithTools(
            provider: .openRouter,
            model: "google/gemini-3.1-flash-lite",
            messages: [.system("SYS"), .user("crea tarea Demo")],
            tools: [tool],
            reasoningEffort: .medium
        ) { call in
            XCTAssertEqual(call.name, "mcp__mlog__add_task")
            return #"{"task":{"id":151,"project":"susurro"}}"#
        }
        for try await event in stream {
            events.append(event)
        }

        XCTAssertEqual(events, [
            .textDelta("Voy a crear la tarea..."),
            .toolStarted(name: "mcp__mlog__add_task"),
            .textDelta("DONE\n#151 creada en susurro"),
            .turnEnded,
        ])

        let requests = capturedRequests.snapshot()
        XCTAssertEqual(requests.count, 2)
        // Turn 2 must preserve reasoning_details on the assistant message and send the tool result.
        let turn2Messages = try XCTUnwrap(requests[1]["messages"]?.arrayValue)
        XCTAssertEqual(turn2Messages.count, 4)
        let assistantMsg = turn2Messages[2]
        XCTAssertEqual(assistantMsg["role"], .string("assistant"))
        XCTAssertEqual(assistantMsg["reasoning_details"], .array([
            .object(["type": .string("reasoning.encrypted"), "data": .string("gemini-thought-sig-123")]),
        ]))
        let toolMsg = turn2Messages[3]
        XCTAssertEqual(toolMsg["role"], .string("tool"))
        XCTAssertEqual(toolMsg["tool_call_id"], .string("tc_1"))
        XCTAssertEqual(toolMsg["name"], .string("mcp__mlog__add_task"))
        XCTAssertEqual(toolMsg["content"], .string(#"{"task":{"id":151,"project":"susurro"}}"#))

        // Verify maxTurns forces one final tool-less turn instead of looping forever.
        capturedRequests.removeAll()
        StubAPIURLProtocol.handler = { request in
            let json = try JSONValue.decode(from: try XCTUnwrap(Self.requestBody(request)))
            capturedRequests.append(json)
            let hasTools = json["tools"] != nil
            let sse = hasTools
                ? #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"loop","type":"function","function":{"name":"mcp__mlog__add_task","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"# + "\ndata: [DONE]\n"
                : #"data: {"choices":[{"delta":{"content":"ANSWER\nLímite alcanzado"},"finish_reason":"stop"}]}"# + "\ndata: [DONE]\n"
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(sse.utf8))
        }

        var cappedEvents: [GroqClient.ChatStreamEvent] = []
        let capped = client.streamChatWithTools(
            provider: .openRouter, model: "google/gemini-3.1-flash-lite",
            messages: [.system("SYS"), .user("loop")], tools: [tool], maxTurns: 1
        ) { _ in "ok" }
        for try await event in capped { cappedEvents.append(event) }
        XCTAssertEqual(capturedRequests.count, 2)
        XCTAssertNotNil(capturedRequests.snapshot()[0]["tools"])
        XCTAssertNil(capturedRequests.snapshot()[1]["tools"])
        XCTAssertEqual(cappedEvents.last, .turnEnded)
    }

    // MARK: - Pipeline apiCommandReply & Groq 429 fallback

    func testAPICommandReplyDiscardsPreToolNarrationAndFallsBackOnlyBeforeFirstEvent() async throws {
        var config = Config.load()
        config.commandProvider = .groq
        config.commandModel = Config.defaultCleanupModel
        let pipeline = DictationPipeline(config: config)

        let events = try await collect(pipeline.apiCommandReply(site: nil) { model in
            if model != Config.fallbackCleanupModel {
                return AsyncThrowingStream { $0.finish(throwing: GroqClient.ClientError.http(.groq, 429, "TPD")) }
            }
            return AsyncThrowingStream { continuation in
                continuation.yield(.textDelta("Buscando en MLog..."))
                continuation.yield(.toolStarted(name: "mcp__mlog__list_tasks"))
                continuation.yield(.textDelta("DONE\n#42 → Hecha"))
                continuation.yield(.turnEnded)
                continuation.finish()
            }
        })
        XCTAssertEqual(events, [.mode(.done), .text("#42 → Hecha")])

        // Failure after a tool started must NOT retry on the fallback model.
        let fallbackCalls = LockedArray<String>()
        let streamAfterTool = pipeline.apiCommandReply(site: nil) { model in
            if model == Config.fallbackCleanupModel { fallbackCalls.append(model) }
            return AsyncThrowingStream { continuation in
                continuation.yield(.toolStarted(name: "mcp__mlog__add_task"))
                continuation.finish(throwing: GroqClient.ClientError.http(.groq, 429, "TPD"))
            }
        }
        do {
            _ = try await collect(streamAfterTool)
            XCTFail("expected 429 after tool start")
        } catch {
            XCTAssertEqual(error as? GroqClient.ClientError, .http(.groq, 429, "TPD"))
        }
        XCTAssertEqual(fallbackCalls.count, 0)
    }

    // MARK: - End-to-end Pipeline with real stdio MCP stub + follow-up

    func testRunAndFollowUpAPICommandWithRealStdioMCPServer() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("susurro-e2e-mcp-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        let mcpScript = scratch.appendingPathComponent("mlog-stub.py")
        try #"""
        #!/usr/bin/env python3
        import json, sys
        for line in sys.stdin:
            msg = json.loads(line)
            m, i = msg.get("method"), msg.get("id")
            if m == "initialize":
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"instructions":"MLog task manager."}}), flush=True)
            elif m == "tools/list":
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"tools":[
                    {"name":"list_tasks","description":"List tasks","inputSchema":{"type":"object","properties":{"project":{"type":"string"}},"additionalProperties":False}},
                    {"name":"move_task","description":"Move task","inputSchema":{"type":"object","properties":{"id":{"type":"integer"},"status":{"type":"string"}},"required":["id","status"],"additionalProperties":False}}
                ]}}), flush=True)
            elif m == "tools/call":
                p = msg["params"]
                if p["name"] == "list_tasks":
                    print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"content":[{"type":"text","text":"#151 MCP en OpenRouter (in_progress)"}]}}), flush=True)
                elif p["name"] == "move_task":
                    args = p["arguments"]
                    print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"content":[{"type":"text","text":f"Moved #{args['id']} -> {args['status']}"}]}}), flush=True)
        """#.write(to: mcpScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mcpScript.path)

        var config = Config.load()
        config.openRouterApiKey = "sk-or-test"
        config.commandProvider = .openRouter
        config.commandModel = "google/gemini-3.1-flash-lite"

        let session = makeStubSession()
        let client = GroqClient(config: config, session: session)
        let pipeline = DictationPipeline(config: config)
        let servers: [String: MCPServerConfig] = [
            "mlog": MCPServerConfig(type: "stdio", command: mcpScript.path),
            "broken": MCPServerConfig(type: "stdio", command: "\(scratch.path)/missing"),
        ]

        // 1. Initial no-selection query: model calls list_tasks and opens Answer Card.
        let requests = LockedArray<JSONValue>()
        StubAPIURLProtocol.handler = { request in
            let json = try JSONValue.decode(from: try XCTUnwrap(Self.requestBody(request)))
            requests.append(json)
            let count = requests.count
            let sse = count == 1
                ? #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"mcp__mlog__list_tasks","arguments":"{\"project\":\"susurro\"}"}}]},"finish_reason":"tool_calls"}]}"# + "\ndata: [DONE]\n"
                : #"data: {"choices":[{"delta":{"content":"ANSWER\n- **#151** MCP en OpenRouter"},"finish_reason":"stop"}]}"# + "\ndata: [DONE]\n"
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(sse.utf8))
        }
        defer { StubAPIURLProtocol.handler = nil }

        let catalog = DataCatalog(vault: Vault(), locale: Locale(identifier: "es"))
        let queryEvents = try await collect(
            pipeline.runAPICommand(instruction: "¿qué tareas tengo en susurro?", selection: nil,
                                   catalog: catalog, mcpServers: servers, client: client)
        )
        XCTAssertEqual(queryEvents, [.mode(.answer), .text("- **#151** MCP en OpenRouter")])

        let firstReq = try XCTUnwrap(requests.snapshot().first)
        let systemPrompt = try XCTUnwrap(firstReq["messages"]?.arrayValue?.first?["content"]?.stringValue)
        XCTAssertTrue(systemPrompt.contains("MLog task manager."))
        XCTAssertTrue(systemPrompt.contains("Unavailable MCP servers"))
        XCTAssertTrue(systemPrompt.contains("broken"))

        let advertisedTools = try XCTUnwrap(firstReq["tools"]?.arrayValue)
        XCTAssertEqual(advertisedTools.compactMap { $0["function"]?["name"]?.stringValue },
                       ["mcp__mlog__list_tasks", "mcp__mlog__move_task"])

        // 2. Voice follow-up on the open card: model calls move_task and returns DONE.
        var thread = AnswerThread(selection: nil, usesCommandProtocol: true)
        thread.ask("¿qué tareas tengo en susurro?")
        thread.hear("- **#151** MCP en OpenRouter")

        requests.removeAll()
        StubAPIURLProtocol.handler = { request in
            let json = try JSONValue.decode(from: try XCTUnwrap(Self.requestBody(request)))
            requests.append(json)
            let count = requests.count
            let sse = count == 1
                ? #"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c2","type":"function","function":{"name":"mcp__mlog__move_task","arguments":"{\"id\":151,\"status\":\"done\"}"}}]},"finish_reason":"tool_calls"}]}"# + "\ndata: [DONE]\n"
                : #"data: {"choices":[{"delta":{"content":"DONE\n#151 → Hecha"},"finish_reason":"stop"}]}"# + "\ndata: [DONE]\n"
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(sse.utf8))
        }

        let followUpEvents = try await collect(
            pipeline.followUpAPICommand(thread: thread, instruction: "marca la 151 como hecha",
                                        mcpServers: servers, client: client)
        )
        XCTAssertEqual(followUpEvents, [.mode(.done), .text("#151 → Hecha")])

        let followUpMsgs = try XCTUnwrap(requests.snapshot().first?["messages"]?.arrayValue)
        XCTAssertEqual(followUpMsgs.map { $0["role"]?.stringValue }, ["system", "user", "assistant", "user"])
        XCTAssertEqual(followUpMsgs[2]["content"]?.stringValue, "- **#151** MCP en OpenRouter")
        XCTAssertTrue(followUpMsgs[3]["content"]?.stringValue?.contains("marca la 151 como hecha") ?? false)

        // 3. Editable selection rewrite works directly without requiring a tool call.
        requests.removeAll()
        StubAPIURLProtocol.handler = { request in
            let json = try JSONValue.decode(from: try XCTUnwrap(Self.requestBody(request)))
            requests.append(json)
            let sse = #"data: {"choices":[{"delta":{"content":"REPLACE\nGood morning"},"finish_reason":"stop"}]}"# + "\ndata: [DONE]\n"
            let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(sse.utf8))
        }
        let selection = CommandSelection(text: "Buenos días", format: .plainText, site: .editable)
        let replaceEvents = try await collect(
            pipeline.runAPICommand(instruction: "tradúcelo al inglés", selection: selection,
                                   catalog: catalog, mcpServers: servers, client: client)
        )
        XCTAssertEqual(replaceEvents, [.mode(.replace), .text("Good morning")])
        let replaceUserMsg = try XCTUnwrap(requests.snapshot().first?["messages"]?.arrayValue?.last?["content"]?.stringValue)
        XCTAssertTrue(replaceUserMsg.contains(#"<selected_text site="editable">"#))
    }

    // MARK: - Opt-in live read-only smoke test (SUSURRO_EVAL=1)

    func testLiveOpenRouterWithConfiguredMCPServersReadOnlyQuery() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SUSURRO_EVAL"] == "1",
                          "Set SUSURRO_EVAL=1 to run the live read-only API + MCP smoke test.")
        let config = Config.load()
        try XCTSkipUnless(config.commandProvider != .claudeCode && config.hasKey(for: config.commandProvider),
                          "Configure an API commandProvider with its API key to run the live MCP smoke test.")
        let servers = MCPServerStore.configuredServers(for: config)
        try XCTSkipUnless(!servers.isEmpty, "No MCP servers configured.")

        let pipeline = DictationPipeline(config: config)
        let catalog = DataCatalog(vault: Vault(), locale: config.dataLocale)

        // 1. Parameterized read-only MCP query.
        let queryEvents = try await collect(
            pipeline.runAPICommand(
                instruction: "¿Qué tareas tengo en progreso en el proyecto susurro? Solo lístalas sin modificar nada.",
                selection: nil,
                catalog: catalog,
                mcpServers: servers
            )
        )
        XCTAssertEqual(queryEvents.first, .mode(.answer), "queryEvents: \(queryEvents)")
        let answerText = queryEvents.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined()
        XCTAssertTrue(answerText.contains("151"), "expected #151 in answer: \(answerText)")

        // 2. Read-only voice follow-up in the Answer Card thread.
        var thread = AnswerThread(selection: nil, usesCommandProtocol: true)
        thread.ask("¿Qué tareas tengo en progreso en el proyecto susurro?")
        thread.hear(answerText)
        let followUpEvents = try await collect(
            pipeline.followUpAPICommand(
                thread: thread,
                instruction: "Dame el detalle de la tarea 151 en una frase, sin modificar nada.",
                mcpServers: servers
            )
        )
        XCTAssertEqual(followUpEvents.first, .mode(.answer), "followUpEvents: \(followUpEvents)")

        // 3. Editable selection rewrite with MCP tools attached.
        let selection = CommandSelection(text: "Nos vemos mañana a las diez.", format: .plainText, site: .editable)
        let replaceEvents = try await collect(
            pipeline.runAPICommand(
                instruction: "Tradúcelo al inglés",
                selection: selection,
                catalog: catalog,
                mcpServers: servers
            )
        )
        XCTAssertEqual(replaceEvents.first, .mode(.replace), "replaceEvents: \(replaceEvents)")
    }

    // MARK: - Helpers

    private func makeStubSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubAPIURLProtocol.self]
        return URLSession(configuration: cfg)
    }

    private func collect(_ stream: AsyncThrowingStream<CommandReply.Event, Error>) async throws -> [CommandReply.Event] {
        var events: [CommandReply.Event] = []
        for try await event in stream {
            if case .text(let more) = event, case .text(let prev)? = events.last {
                events[events.count - 1] = .text(prev + more)
            } else {
                events.append(event)
            }
        }
        return events
    }

    private static func requestBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count > 0 { data.append(buffer, count: count) } else { break }
        }
        return data
    }
}

private final class StubAPIURLProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class LockedArray<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Element] = []

    var count: Int {
        lock.lock(); defer { lock.unlock() }; return items.count
    }

    func append(_ item: Element) {
        lock.lock(); defer { lock.unlock() }; items.append(item)
    }

    func removeAll() {
        lock.lock(); defer { lock.unlock() }; items.removeAll()
    }

    func snapshot() -> [Element] {
        lock.lock(); defer { lock.unlock() }; return items
    }
}
