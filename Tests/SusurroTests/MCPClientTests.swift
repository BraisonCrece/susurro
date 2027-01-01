import Foundation
import XCTest
@testable import Susurro

final class MCPClientTests: XCTestCase {
    // MARK: - JSONValue & Schema Sanitization

    func testJSONValuePreservesBooleansNumbersStringsArraysAndObjects() throws {
        let raw = #"{"flag":true,"zero":0,"num":1.5,"nil":null,"list":[false,42,"ok"]}"#
        let value = try JSONValue.decode(from: Data(raw.utf8))
        XCTAssertEqual(value["flag"], .bool(true))
        XCTAssertEqual(value["zero"], .int(0))
        XCTAssertEqual(value["num"], .double(1.5))
        XCTAssertEqual(value["nil"], .null)
        XCTAssertEqual(value["list"]?.arrayValue, [.bool(false), .int(42), .string("ok")])

        let roundTripped = try JSONValue.decode(from: try value.encodedData())
        XCTAssertEqual(roundTripped, value)
    }

    func testSanitizeToolSchemaNormalizesMLogAndPydanticSchemasForGeminiAndGroq() throws {
        // Real mlog patterns: nullable union types, nested objects, additionalProperties, empty list_projects.
        let mlogAddTask = try JSONValue.decode(from: Data(#"""
        {
          "$schema": "https://json-schema.org/draft/2020-12/schema",
          "type": "object",
          "additionalProperties": false,
          "required": ["title", "nonexistent"],
          "properties": {
            "title": { "type": "string", "description": "Task title" },
            "remind_before": {
              "type": ["null", "array"],
              "items": { "type": "string" },
              "description": "Offsets"
            },
            "recurrence": {
              "type": ["null", "object"],
              "additionalProperties": false,
              "required": ["freq"],
              "properties": {
                "freq": { "type": "string", "enum": ["daily", "weekly"] },
                "interval": { "type": "integer" }
              }
            },
            "recursive": { "type": ["null", "boolean"] },
            "tags": { "type": "array" },
            "note": {
              "description": "Optional note",
              "anyOf": [{ "type": "string" }, { "type": "null" }]
            }
          }
        }
        """#.utf8))

        let clean = JSONValue.sanitizeToolSchema(mlogAddTask)
        XCTAssertEqual(clean["type"], .string("object"))
        XCTAssertNil(clean["$schema"])
        XCTAssertNil(clean["additionalProperties"])
        XCTAssertEqual(clean["required"], .array([.string("title")]))

        let props = try XCTUnwrap(clean["properties"]?.objectValue)
        XCTAssertEqual(props["remind_before"]?["type"], .string("array"))
        XCTAssertEqual(props["remind_before"]?["items"]?["type"], .string("string"))
        XCTAssertEqual(props["recurrence"]?["type"], .string("object"))
        XCTAssertNil(props["recurrence"]?["additionalProperties"])
        XCTAssertEqual(props["recurrence"]?["required"], .array([.string("freq")]))
        XCTAssertEqual(props["recursive"]?["type"], .string("boolean"))
        XCTAssertEqual(props["tags"]?["items"]?["type"], .string("string"))
        XCTAssertEqual(props["note"]?["type"], .string("string"))
        XCTAssertEqual(props["note"]?["description"], .string("Optional note"))

        // list_projects has no properties key at all; OpenAI/Gemini expect an explicit empty object.
        let listProjects = try JSONValue.decode(from: Data(#"{"type":"object","additionalProperties":false}"#.utf8))
        let cleanEmpty = JSONValue.sanitizeToolSchema(listProjects)
        XCTAssertEqual(cleanEmpty, .object(["type": .string("object"), "properties": .object([:])]))
    }

    // MARK: - Config & MCPServerStore

    func testConfigPersistsMCPServersOnlyWhenNonEmpty() throws {
        let scratch = makeScratchDir("susurro-mcp-config")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let previousHome = getenv("HOME").map { String(cString: $0) }
        setenv("HOME", scratch.path, 1)
        defer {
            if let previousHome { setenv("HOME", previousHome, 1) } else { unsetenv("HOME") }
        }

        var config = Config.load()
        XCTAssertTrue(config.mcpServers.isEmpty)
        try config.save()
        XCTAssertFalse(try String(contentsOf: Config.configURL, encoding: .utf8).contains("mcpServers"))

        config.mcpServers = [
            "mlog": MCPServerConfig(type: "stdio", command: "/usr/local/bin/mlog", args: ["mcp"]),
            "remote": MCPServerConfig(type: "http", url: "https://mcp.example/v1", headers: ["Authorization": "Bearer x"]),
        ]
        try config.save()
        let reloaded = Config.load()
        XCTAssertEqual(reloaded.mcpServers, config.mcpServers)
    }

    func testServerStoreMergesDedicatedClaudeJSONAndConfigServersWhileSkippingHomeClaudeJSON() throws {
        let scratch = makeScratchDir("susurro-mcp-store")
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Put a server in ~/.claude.json — empty claudeConfigDir must NOT pull it into API mode.
        let homeJSON = #"{"mcpServers":{"home-only":{"command":"/bin/echo","args":["hi"]}}}"#
        try homeJSON.write(to: scratch.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        let dedicatedDir = scratch.appendingPathComponent(".config/susurro/claude", isDirectory: true)
        try FileManager.default.createDirectory(at: dedicatedDir, withIntermediateDirectories: true)
        let dedicatedJSON = #"""
        {
          "mcpServers": {
            "mlog": { "type": "stdio", "command": "/opt/mlog", "args": ["mcp"], "env": {} },
            "other": { "command": "/opt/other" },
            "broken": "not-an-object"
          }
        }
        """#
        try dedicatedJSON.write(to: dedicatedDir.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)

        let env = ["HOME": scratch.path, "PATH": "/usr/bin:/bin"]
        var config = Config.load()
        config.claudeConfigDir = ""
        config.mcpServers = [:]
        XCTAssertEqual(MCPServerStore.configuredServers(for: config, environment: env), [:])

        config.claudeConfigDir = "~/.config/susurro/claude"
        config.mcpServers = [
            "mlog": MCPServerConfig(type: "stdio", command: "/override/mlog", args: ["mcp"]),
            "extra": MCPServerConfig(url: "https://extra.example/mcp"),
        ]
        let merged = MCPServerStore.configuredServers(for: config, environment: env)
        XCTAssertEqual(merged.keys.sorted(), ["extra", "mlog", "other"])
        XCTAssertEqual(merged["mlog"]?.command, "/override/mlog")
        XCTAssertEqual(merged["other"]?.transport, .stdio(command: "/opt/other", args: [], env: [:]))
        XCTAssertEqual(merged["extra"]?.transport, .http(url: URL(string: "https://extra.example/mcp")!, headers: [:]))
    }

    // MARK: - Stdio Transport & MCPClient

    func testStdioClientHandlesInitializePingPaginationAndToolCalls() async throws {
        let scratch = makeScratchDir("susurro-mcp-stdio")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let stub = scratch.appendingPathComponent("fake-mcp.py")
        try #"""
        #!/usr/bin/env python3
        import json, sys

        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            msg = json.loads(line)
            method = msg.get("method")
            req_id = msg.get("id")
            if method == "initialize":
                print(json.dumps({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "protocolVersion": "2025-03-26",
                        "capabilities": {"tools": {}},
                        "instructions": "Use fake-mcp to manage tasks."
                    }
                }), flush=True)
            elif method == "notifications/initialized":
                pass
            elif method == "tools/list":
                cursor = (msg.get("params") or {}).get("cursor")
                if not cursor:
                    # Send a server-initiated ping before answering tools/list.
                    print(json.dumps({"jsonrpc": "2.0", "id": 999, "method": "ping"}), flush=True)
                    pong = json.loads(sys.stdin.readline())
                    assert pong.get("id") == 999 and "result" in pong
                    print(json.dumps({
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "tools": [{"name": "list_projects", "description": "List projects", "inputSchema": {"type": "object"}}],
                            "nextCursor": "page2"
                        }
                    }), flush=True)
                else:
                    print(json.dumps({
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {
                            "tools": [{"name": "add_task", "description": "Add task", "inputSchema": {"type": "object", "properties": {"title": {"type": "string"}}, "required": ["title"]}}]
                        }
                    }), flush=True)
            elif method == "tools/call":
                params = msg["params"]
                name = params["name"]
                args = params.get("arguments") or {}
                if name == "add_task":
                    print(json.dumps({
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {"content": [{"type": "text", "text": f"Created #{args.get('title')}"}]}
                    }), flush=True)
                elif name == "fail_soft":
                    print(json.dumps({
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {"isError": True, "content": [{"type": "text", "text": "project not found"}]}
                    }), flush=True)
                else:
                    print(json.dumps({
                        "jsonrpc": "2.0",
                        "id": req_id,
                        "result": {"structuredContent": {"projects": ["susurro", "whitebox"]}}
                    }), flush=True)
        """#.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let transport = try MCPStdioTransport(executable: stub, arguments: [],
                                              environment: ClaudeCodeCLI.processEnvironment(configDir: nil))
        let client = MCPClient(serverName: "fake", transport: transport)
        defer { Task { await client.close() } }

        try await client.initialize()
        let instructions = await client.instructions
        XCTAssertEqual(instructions, "Use fake-mcp to manage tasks.")

        let tools = try await client.listTools()
        XCTAssertEqual(tools.map(\.name), ["list_projects", "add_task"])

        let created = try await client.callTool(name: "add_task", arguments: .object(["title": .string("151")]))
        XCTAssertEqual(created, MCPToolResult(text: "Created #151", isError: false))

        let softErr = try await client.callTool(name: "fail_soft", arguments: .object([:]))
        XCTAssertEqual(softErr, MCPToolResult(text: "project not found", isError: true))

        let structured = try await client.callTool(name: "list_projects", arguments: .object([:]))
        XCTAssertEqual(structured, MCPToolResult(text: #"{"projects":["susurro","whitebox"]}"#, isError: false))

        await client.close()
    }

    func testStdioClientSurfacesCrashAndTimeoutCleanly() async throws {
        let scratch = makeScratchDir("susurro-mcp-fail")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let crasher = scratch.appendingPathComponent("crash.sh")
        try "#!/bin/sh\necho 'boom on stderr' >&2\nexit 2\n".write(to: crasher, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: crasher.path)

        let crashTransport = try MCPStdioTransport(executable: crasher, arguments: [],
                                                   environment: ["HOME": scratch.path, "PATH": "/usr/bin:/bin"])
        let crashClient = MCPClient(serverName: "crash", transport: crashTransport)
        do {
            try await crashClient.initialize()
            XCTFail("expected crash error")
        } catch let error as MCPError {
            if case .processExited(_, let detail) = error {
                XCTAssertTrue(detail.contains("boom on stderr") || detail.isEmpty, detail)
            } else {
                XCTFail("unexpected MCPError: \(error)")
            }
        }
        await crashClient.close()

        let sleeper = scratch.appendingPathComponent("hang.sh")
        try "#!/bin/sh\nsleep 30\n".write(to: sleeper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sleeper.path)

        let hangTransport = try MCPStdioTransport(executable: sleeper, arguments: [],
                                                  environment: ["HOME": scratch.path, "PATH": "/usr/bin:/bin"])
        let hangClient = MCPClient(serverName: "hang", transport: hangTransport, handshakeTimeout: .milliseconds(150))
        do {
            try await hangClient.initialize()
            XCTFail("expected timeout")
        } catch {
            XCTAssertEqual(error as? MCPError, .timeout("initialize"))
        }
        await hangClient.close()
    }

    // MARK: - Streamable HTTP Transport

    func testHTTPTransportSupportsJSONSSESessionIDAndCustomHeaders() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubMCPURLProtocol.self]
        let session = URLSession(configuration: config)

        StubMCPURLProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok")
            let body = try XCTUnwrap(Self.requestBody(request))
            let json = try JSONValue.decode(from: body)
            let method = json["method"]?.stringValue
            let id = json["id"]?.intValue ?? 0
            switch method {
            case "initialize":
                let resp = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "application/json", "Mcp-Session-Id": "sess-xyz"]
                )!
                let data = Data(#"{"jsonrpc":"2.0","id":\#(id),"result":{"instructions":"Remote OK"}}"#.utf8)
                return (resp, data)
            case "notifications/initialized":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Mcp-Session-Id"), "sess-xyz")
                let resp = HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: nil)!
                return (resp, Data())
            case "tools/list":
                XCTAssertEqual(request.value(forHTTPHeaderField: "Mcp-Session-Id"), "sess-xyz")
                let resp = HTTPURLResponse(
                    url: request.url!, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "text/event-stream"]
                )!
                let sse = """
                event: message
                data: {"jsonrpc":"2.0","id":\(id),"result":{"tools":[{"name":"ping_tool","description":"Ping","inputSchema":{"type":"object"}}]}}

                """
                return (resp, Data(sse.utf8))
            default:
                let resp = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (resp, Data("unexpected".utf8))
            }
        }
        defer { StubMCPURLProtocol.handler = nil }

        let transport = MCPHTTPTransport(url: URL(string: "https://mcp.example/v1")!,
                                         headers: ["Authorization": "Bearer tok"],
                                         session: session)
        let client = MCPClient(serverName: "remote", transport: transport)
        try await client.initialize()
        let instructions = await client.instructions
        XCTAssertEqual(instructions, "Remote OK")
        let tools = try await client.listTools()
        XCTAssertEqual(tools.map(\.name), ["ping_tool"])
    }

    // MARK: - MCPHub

    func testHubNamespacesToolsGracefullySkipsBrokenServersAndRecoversFromBadArguments() async throws {
        let scratch = makeScratchDir("susurro-mcp-hub")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let stub = scratch.appendingPathComponent("ok-mcp.py")
        try #"""
        #!/usr/bin/env python3
        import json, sys
        for line in sys.stdin:
            msg = json.loads(line)
            m = msg.get("method")
            i = msg.get("id")
            if m == "initialize":
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"instructions":"MLog ready"}}), flush=True)
            elif m == "tools/list":
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"tools":[{"name":"echo","description":"Echo","inputSchema":{"type":"object","properties":{"msg":{"type":"string"}}}}]}}), flush=True)
            elif m == "tools/call":
                args = msg["params"].get("arguments") or {}
                print(json.dumps({"jsonrpc":"2.0","id":i,"result":{"content":[{"type":"text","text":"ECHO:" + str(args.get("msg", ""))}]}}), flush=True)
        """#.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        let servers: [String: MCPServerConfig] = [
            "mlog": MCPServerConfig(type: "stdio", command: stub.path),
            "missing": MCPServerConfig(type: "stdio", command: "\(scratch.path)/does-not-exist"),
        ]
        let hub = await MCPHub.connect(servers: servers)
        defer { Task { await hub.closeAll() } }

        XCTAssertEqual(hub.tools.map(\.wireName), ["mcp__mlog__echo"])
        XCTAssertEqual(hub.serverInstructions, [.init(serverName: "mlog", instructions: "MLog ready")])
        XCTAssertEqual(hub.failures.map(\.serverName), ["missing"])

        let ok = await hub.callTool(wireName: "mcp__mlog__echo", argumentsJSON: #"{"msg":"hola"}"#)
        XCTAssertEqual(ok, "ECHO:hola")

        let emptyArgs = await hub.callTool(wireName: "mcp__mlog__echo", argumentsJSON: "")
        XCTAssertEqual(emptyArgs, "ECHO:")

        let invalidJSON = await hub.callTool(wireName: "mcp__mlog__echo", argumentsJSON: "{bad")
        XCTAssertTrue(invalidJSON.hasPrefix("Error:"))

        let unknown = await hub.callTool(wireName: "mcp__mlog__nope", argumentsJSON: "{}")
        XCTAssertTrue(unknown.hasPrefix("Error:"))

        await hub.closeAll()
    }

    func testWireNameSanitizesTruncatesAndDeduplicates() {
        var used = Set<String>()
        XCTAssertEqual(MCPHub.wireName(server: "my.server", tool: "add/task", used: &used),
                       "mcp__my_server__add_task")
        // Same sanitized result gets deduplicated.
        XCTAssertEqual(MCPHub.wireName(server: "my:server", tool: "add task", used: &used),
                       "mcp__my_server__add_task_2")

        let longTool = String(repeating: "a", count: 80)
        let first = MCPHub.wireName(server: "srv", tool: longTool, used: &used)
        let second = MCPHub.wireName(server: "srv", tool: longTool, used: &used)
        XCTAssertEqual(first.count, 64)
        XCTAssertEqual(second.count, 64)
        XCTAssertNotEqual(first, second)
    }

    // MARK: - Helpers

    private func makeScratchDir(_ prefix: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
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

private final class StubMCPURLProtocol: URLProtocol {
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
