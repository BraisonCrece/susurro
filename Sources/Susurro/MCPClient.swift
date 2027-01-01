import Darwin
import Foundation

/// Configuration for one MCP server, matching the standard `.claude.json` `mcpServers` schema.
struct MCPServerConfig: Codable, Equatable, Sendable {
    enum Transport: Equatable, Sendable {
        case stdio(command: String, args: [String], env: [String: String])
        case http(url: URL, headers: [String: String])
        case unsupported(String)
    }

    var type: String?
    var command: String?
    var args: [String]?
    var env: [String: String]?
    var url: String?
    var headers: [String: String]?

    init(type: String? = nil, command: String? = nil, args: [String]? = nil,
         env: [String: String]? = nil, url: String? = nil, headers: [String: String]? = nil) {
        self.type = type
        self.command = command
        self.args = args
        self.env = env
        self.url = url
        self.headers = headers
    }

    var transport: Transport {
        let normalizedType = type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedType == "http" || normalizedType == "streamable-http"
            || (normalizedType == nil && command == nil && url != nil) {
            if let raw = url?.trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = URL(string: raw),
               let scheme = parsed.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                return .http(url: parsed, headers: headers ?? [:])
            }
            return .unsupported("invalid-http-url")
        }
        if normalizedType == nil || normalizedType == "stdio" {
            if let cmd = command?.trimmingCharacters(in: .whitespacesAndNewlines), !cmd.isEmpty {
                return .stdio(command: cmd, args: args ?? [], env: env ?? [:])
            }
            return .unsupported("missing-command")
        }
        return .unsupported(normalizedType ?? "unknown")
    }
}

/// Discovers and merges MCP server definitions for API Command Mode (Groq / OpenRouter).
enum MCPServerStore {
    /// Reads `mcpServers` entries from a `.claude.json` file, skipping individual malformed entries.
    static func readServers(fromClaudeJSON file: URL) -> [String: MCPServerConfig] {
        guard let data = try? Data(contentsOf: file),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawServers = root["mcpServers"] as? [String: Any]
        else { return [:] }

        var result: [String: MCPServerConfig] = [:]
        let decoder = JSONDecoder()
        for (name, value) in rawServers {
            guard JSONSerialization.isValidJSONObject(value),
                  let entryData = try? JSONSerialization.data(withJSONObject: value),
                  let config = try? decoder.decode(MCPServerConfig.self, from: entryData)
            else { continue }
            result[name] = config
        }
        return result
    }

    /// Returns the effective MCP servers for API-based Command Mode.
    /// When `config.claudeConfigDir` is set (e.g. Susurro's dedicated `~/.config/susurro/claude`),
    /// its `.claude.json` servers are inherited automatically so switching providers keeps working;
    /// servers declared directly in `config.mcpServers` merge on top. An empty `claudeConfigDir`
    /// intentionally skips `~/.claude.json` so unrelated coding-agent servers are not spawned on
    /// every voice command.
    static func configuredServers(for config: Config,
                                  environment: [String: String] = ProcessInfo.processInfo.environment)
        -> [String: MCPServerConfig] {
        var merged: [String: MCPServerConfig] = [:]
        if let dir = ClaudeCodeCLI.expandedConfigDir(config.claudeConfigDir, environment: environment) {
            merged = readServers(fromClaudeJSON: dir.appendingPathComponent(".claude.json"))
        }
        for (name, server) in config.mcpServers {
            merged[name] = server
        }
        return merged
    }

    static func serverNames(for config: Config,
                            environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        configuredServers(for: config, environment: environment).keys.sorted()
    }

    static func mlogConfig(environment: [String: String] = ProcessInfo.processInfo.environment,
                           fileManager: FileManager = .default) -> MCPServerConfig? {
        guard let binary = ClaudeCodeCLI.resolveMLogBinary(environment: environment, fileManager: fileManager)
        else { return nil }
        return MCPServerConfig(type: "stdio", command: binary.path, args: ["mcp"])
    }
}

/// Tool definition advertised by an MCP server via `tools/list`.
struct MCPTool: Equatable, Sendable {
    let name: String
    let description: String
    let inputSchema: JSONValue
}

/// Result returned by an MCP server from `tools/call`.
struct MCPToolResult: Equatable, Sendable {
    let text: String
    let isError: Bool
}

enum MCPError: LocalizedError, Equatable, Sendable {
    case executableNotFound(String)
    case unsupportedTransport(String)
    case protocolError(String)
    case rpcError(code: Int, message: String)
    case httpError(Int, String)
    case processExited(Int32, String)
    case timeout(String)
    case closed

    var errorDescription: String? {
        switch self {
        case .executableNotFound(let command):
            "No se encontró el ejecutable MCP «\(command)»"
        case .unsupportedTransport(let kind):
            "Transporte MCP no soportado: \(kind)"
        case .protocolError(let detail):
            "Error de protocolo MCP: \(detail)"
        case .rpcError(_, let message):
            message
        case .httpError(let code, let body):
            body.isEmpty ? "MCP HTTP \(code)" : "MCP HTTP \(code): \(body)"
        case .processExited(let status, let detail):
            detail.isEmpty ? "El servidor MCP terminó (código \(status))" : "El servidor MCP falló: \(detail)"
        case .timeout(let method):
            "Tiempo de espera agotado en MCP (\(method))"
        case .closed:
            "Conexión MCP cerrada"
        }
    }
}

protocol MCPTransport: Sendable {
    func request(method: String, params: JSONValue?, timeout: Duration) async throws -> JSONValue
    func notify(method: String, params: JSONValue?) async throws
    func close() async
}

// MARK: - Stdio JSON-RPC 2.0 Transport

/// Newline-delimited JSON-RPC 2.0 client over a child process's stdin/stdout pipes.
actor MCPStdioTransport: MCPTransport {
    private let process: Process
    private let stdinHandle: FileHandle
    private let stdoutHandle: FileHandle
    private let stderrHandle: FileHandle
    private let stderrTail: LockedTailBuffer
    private let lineContinuation: AsyncStream<Data>.Continuation
    private var incomingLines: AsyncStream<Data>?
    private var readerTask: Task<Void, Never>?
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var closed = false

    init(executable: URL, arguments: [String], environment: [String: String]) throws {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: ClaudeCodeCLI.homeDirectory(in: environment),
                                          isDirectory: true)

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        // Prevent SIGPIPE from killing the host app if a child MCP server exits mid-write.
        _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stderrTail = LockedTailBuffer(maxBytes: 4096)
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                stderrTail.append(chunk)
            }
        }

        let (lineStream, lineContinuation) = AsyncStream<Data>.makeStream()
        let lineBuffer = LockedLineBuffer()
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                if let trailing = lineBuffer.flush() {
                    lineContinuation.yield(trailing)
                }
                lineContinuation.finish()
            } else {
                for line in lineBuffer.append(chunk) {
                    lineContinuation.yield(line)
                }
            }
        }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            lineContinuation.finish()
            throw error
        }

        self.process = process
        self.stdinHandle = stdinPipe.fileHandleForWriting
        self.stdoutHandle = stdoutPipe.fileHandleForReading
        self.stderrHandle = stderrPipe.fileHandleForReading
        self.stderrTail = stderrTail
        self.lineContinuation = lineContinuation
        self.incomingLines = lineStream
        self.readerTask = nil
    }

    private func ensureReaderStarted() {
        guard readerTask == nil, let stream = incomingLines else { return }
        incomingLines = nil
        readerTask = Task { [weak self] in
            for await line in stream {
                await self?.handleIncomingLine(line)
            }
            await self?.handleEOF()
        }
    }

    func request(method: String, params: JSONValue?, timeout: Duration) async throws -> JSONValue {
        guard !closed else { throw MCPError.closed }
        ensureReaderStarted()
        let id = nextID
        nextID += 1

        var payload: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "id": .int(Int64(id)),
            "method": .string(method),
        ]
        if let params { payload["params"] = params }
        let lineData = try encodeLine(.object(payload))

        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            await self?.failPending(id: id, error: MCPError.timeout(method))
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if closed {
                    continuation.resume(throwing: MCPError.closed)
                    return
                }
                pending[id] = continuation
                do {
                    try stdinHandle.write(contentsOf: lineData)
                } catch {
                    if let pendingCont = pending.removeValue(forKey: id) {
                        pendingCont.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            Task { await self.failPending(id: id, error: CancellationError()) }
        }
    }

    func notify(method: String, params: JSONValue?) async throws {
        guard !closed else { throw MCPError.closed }
        var payload: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "method": .string(method),
        ]
        if let params { payload["params"] = params }
        try stdinHandle.write(contentsOf: encodeLine(.object(payload)))
    }

    func close() async {
        guard !closed else { return }
        closed = true
        let waiting = pending
        pending.removeAll()
        for continuation in waiting.values {
            continuation.resume(throwing: MCPError.closed)
        }
        stdoutHandle.readabilityHandler = nil
        stderrHandle.readabilityHandler = nil
        lineContinuation.finish()
        incomingLines = nil
        readerTask?.cancel()
        readerTask = nil
        try? stdinHandle.close()
        if process.isRunning {
            process.terminate()
        }
    }

    private func encodeLine(_ value: JSONValue) throws -> Data {
        var data = try value.encodedData()
        data.append(UInt8(ascii: "\n"))
        return data
    }

    private func handleIncomingLine(_ data: Data) {
        guard !data.isEmpty,
              let message = try? JSONValue.decode(from: data),
              case .object(let dict) = message
        else { return }

        // Server-initiated request (has both method and id): answer ping, reject others cleanly.
        if let method = dict["method"]?.stringValue, let requestID = dict["id"], requestID != .null {
            let reply: JSONValue
            if method == "ping" {
                reply = .object(["jsonrpc": .string("2.0"), "id": requestID, "result": .object([:])])
            } else {
                reply = .object([
                    "jsonrpc": .string("2.0"),
                    "id": requestID,
                    "error": .object(["code": .int(-32601), "message": .string("Method not found")]),
                ])
            }
            if let encoded = try? encodeLine(reply) {
                try? stdinHandle.write(contentsOf: encoded)
            }
            return
        }

        // Response to one of our requests.
        guard let id = dict["id"]?.intValue,
              let continuation = pending.removeValue(forKey: id)
        else { return }

        if let errorObj = dict["error"]?.objectValue {
            let code = errorObj["code"]?.intValue ?? -1
            let msg = errorObj["message"]?.stringValue ?? "MCP error \(code)"
            continuation.resume(throwing: MCPError.rpcError(code: code, message: msg))
        } else {
            continuation.resume(returning: dict["result"] ?? .object([:]))
        }
    }

    private func handleEOF() {
        guard !closed else { return }
        closed = true
        let waiting = pending
        pending.removeAll()
        let status = process.isRunning ? Int32(-1) : process.terminationStatus
        let detail = stderrTail.string.trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped = detail.count > 200 ? String(detail.prefix(200)) + "…" : detail
        let error = MCPError.processExited(status, clipped)
        for continuation in waiting.values {
            continuation.resume(throwing: error)
        }
    }

    private func failPending(id: Int, error: Error) {
        guard let continuation = pending.removeValue(forKey: id) else { return }
        continuation.resume(throwing: error)
    }
}

// MARK: - Streamable HTTP JSON-RPC 2.0 Transport

/// MCP Streamable HTTP transport (JSON-RPC over HTTP POST, accepting JSON or SSE responses).
actor MCPHTTPTransport: MCPTransport {
    private let url: URL
    private let headers: [String: String]
    private let session: URLSession
    private var sessionID: String?
    private var nextID = 1

    init(url: URL, headers: [String: String], session: URLSession = .shared) {
        self.url = url
        self.headers = headers
        self.session = session
    }

    func request(method: String, params: JSONValue?, timeout: Duration) async throws -> JSONValue {
        let id = nextID
        nextID += 1
        var payload: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "id": .int(Int64(id)),
            "method": .string(method),
        ]
        if let params { payload["params"] = params }

        let (data, http) = try await post(.object(payload), timeout: timeout)
        if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id"), !sid.isEmpty {
            sessionID = sid
        }

        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let message: JSONValue
        if contentType.contains("text/event-stream") {
            guard let parsed = Self.extractRPCResponse(fromSSE: data, matchingID: id) else {
                throw MCPError.protocolError("Respuesta SSE sin resultado JSON-RPC")
            }
            message = parsed
        } else {
            guard let parsed = try? JSONValue.decode(from: data) else {
                throw MCPError.protocolError("Respuesta JSON-RPC inválida")
            }
            message = parsed
        }

        if let errorObj = message["error"]?.objectValue {
            let code = errorObj["code"]?.intValue ?? -1
            let msg = errorObj["message"]?.stringValue ?? "MCP error \(code)"
            throw MCPError.rpcError(code: code, message: msg)
        }
        return message["result"] ?? .object([:])
    }

    func notify(method: String, params: JSONValue?) async throws {
        var payload: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "method": .string(method),
        ]
        if let params { payload["params"] = params }
        _ = try await post(.object(payload), timeout: .seconds(10))
    }

    func close() async {}

    private func post(_ body: JSONValue, timeout: Duration) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        let comps = timeout.components
        request.timeoutInterval = max(1, TimeInterval(comps.seconds) + TimeInterval(comps.attoseconds) / 1e18)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let sessionID {
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        }
        request.httpBody = try body.encodedData()

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw MCPError.protocolError("Respuesta HTTP inválida")
        }
        guard (200..<300).contains(http.statusCode) else {
            let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let clipped = text.count > 160 ? String(text.prefix(160)) + "…" : text
            throw MCPError.httpError(http.statusCode, clipped)
        }
        return (data, http)
    }

    static func extractRPCResponse(fromSSE data: Data, matchingID id: Int) -> JSONValue? {
        let text = String(decoding: data, as: UTF8.self)
        var fallback: JSONValue?
        for rawLine in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard line.hasPrefix("data:") else { continue }
            var payload = line.dropFirst("data:".count)
            if payload.hasPrefix(" ") { payload = payload.dropFirst() }
            guard !payload.isEmpty,
                  let decoded = try? JSONValue.decode(from: Data(payload.utf8)),
                  case .object = decoded
            else { continue }
            if decoded["id"]?.intValue == id {
                return decoded
            }
            if decoded["result"] != nil || decoded["error"] != nil {
                fallback = decoded
            }
        }
        return fallback
    }
}

// MARK: - MCP Client

/// Speaks MCP (`initialize`, `tools/list`, `tools/call`) over any `MCPTransport`.
actor MCPClient {
    static let protocolVersion = "2025-03-26"
    private static let maxToolOutputCharacters = 48_000
    private static let maxListPages = 20

    let serverName: String
    private let transport: any MCPTransport
    private let handshakeTimeout: Duration
    private let callTimeout: Duration
    private(set) var instructions: String?

    init(serverName: String, transport: any MCPTransport,
         handshakeTimeout: Duration = .seconds(15), callTimeout: Duration = .seconds(30)) {
        self.serverName = serverName
        self.transport = transport
        self.handshakeTimeout = handshakeTimeout
        self.callTimeout = callTimeout
    }

    func initialize() async throws {
        let params: JSONValue = .object([
            "protocolVersion": .string(Self.protocolVersion),
            "capabilities": .object([:]),
            "clientInfo": .object([
                "name": .string("susurro"),
                "version": .string("1.0"),
            ]),
        ])
        let result = try await transport.request(method: "initialize", params: params, timeout: handshakeTimeout)
        if let text = result["instructions"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            instructions = text
        }
        try? await transport.notify(method: "notifications/initialized", params: nil)
    }

    func listTools() async throws -> [MCPTool] {
        var tools: [MCPTool] = []
        var cursor: String?
        for _ in 0..<Self.maxListPages {
            let params: JSONValue = cursor.map { .object(["cursor": .string($0)]) } ?? .object([:])
            let result = try await transport.request(method: "tools/list", params: params, timeout: handshakeTimeout)
            for item in result["tools"]?.arrayValue ?? [] {
                guard let name = item["name"]?.stringValue, !name.isEmpty else { continue }
                let description = item["description"]?.stringValue ?? ""
                let schema = item["inputSchema"] ?? .object(["type": .string("object"), "properties": .object([:])])
                tools.append(MCPTool(name: name, description: description, inputSchema: schema))
            }
            if let next = result["nextCursor"]?.stringValue, !next.isEmpty {
                cursor = next
            } else {
                break
            }
        }
        return tools
    }

    func callTool(name: String, arguments: JSONValue) async throws -> MCPToolResult {
        let safeArgs: JSONValue = arguments.objectValue != nil ? arguments : .object([:])
        let params: JSONValue = .object([
            "name": .string(name),
            "arguments": safeArgs,
        ])
        let result = try await transport.request(method: "tools/call", params: params, timeout: callTimeout)
        let isError = result["isError"]?.boolValue ?? false
        let formatted = Self.formatToolOutput(result)
        return MCPToolResult(text: formatted, isError: isError)
    }

    func close() async {
        await transport.close()
    }

    static func formatToolOutput(_ result: JSONValue) -> String {
        var parts: [String] = []
        for item in result["content"]?.arrayValue ?? [] {
            switch item["type"]?.stringValue {
            case "text":
                if let text = item["text"]?.stringValue, !text.isEmpty {
                    parts.append(text)
                }
            case "resource":
                if let text = item["resource"]?["text"]?.stringValue, !text.isEmpty {
                    parts.append(text)
                }
            case let other?:
                parts.append("[\(other)]")
            case nil:
                break
            }
        }
        if parts.isEmpty, let structured = result["structuredContent"], structured != .null,
           let json = structured.encodedString(sortedKeys: true) {
            parts.append(json)
        }
        let combined = parts.isEmpty ? "{}" : parts.joined(separator: "\n")
        if combined.count > maxToolOutputCharacters {
            return String(combined.prefix(maxToolOutputCharacters)) + "\n…[truncado]"
        }
        return combined
    }
}

// MARK: - Multi-server Hub

/// Connects all configured MCP servers for a single Command Mode run, exposes namespaced tools
/// (`mcp__<server>__<tool>`), dispatches calls, and tears down cleanly when done.
struct MCPHub: Sendable {
    struct BoundTool: Equatable, Sendable {
        let wireName: String
        let serverName: String
        let tool: MCPTool
    }

    struct ServerInstruction: Equatable, Sendable {
        let serverName: String
        let instructions: String
    }

    struct ConnectionFailure: Equatable, Sendable {
        let serverName: String
        let message: String
    }

    let tools: [BoundTool]
    let serverInstructions: [ServerInstruction]
    let failures: [ConnectionFailure]

    private let clients: [String: MCPClient]
    private let dispatchTable: [String: (serverName: String, toolName: String)]

    init(clients: [String: MCPClient], tools: [BoundTool],
         serverInstructions: [ServerInstruction], failures: [ConnectionFailure]) {
        self.clients = clients
        self.tools = tools
        self.serverInstructions = serverInstructions
        self.failures = failures
        var table: [String: (String, String)] = [:]
        for bound in tools {
            table[bound.wireName] = (bound.serverName, bound.tool.name)
        }
        self.dispatchTable = table
    }

    /// Connects all servers in parallel, keeping any that succeed and recording failures for the rest.
    static func connect(servers: [String: MCPServerConfig],
                        environment: [String: String] = ProcessInfo.processInfo.environment,
                        session: URLSession = .shared,
                        handshakeTimeout: Duration = .seconds(15),
                        callTimeout: Duration = .seconds(30)) async -> MCPHub {
        guard !servers.isEmpty else {
            return MCPHub(clients: [:], tools: [], serverInstructions: [], failures: [])
        }

        enum ServerOutcome: Sendable {
            case connected(name: String, client: MCPClient, tools: [MCPTool], instructions: String?)
            case failed(name: String, message: String)
        }

        let sortedNames = servers.keys.sorted()
        var outcomes: [ServerOutcome] = []
        await withTaskGroup(of: ServerOutcome.self) { group in
            for name in sortedNames {
                guard let serverConfig = servers[name] else { continue }
                group.addTask {
                    do {
                        let transport = try Self.makeTransport(for: serverConfig, environment: environment,
                                                               session: session)
                        let client = MCPClient(serverName: name, transport: transport,
                                               handshakeTimeout: handshakeTimeout, callTimeout: callTimeout)
                        do {
                            try await client.initialize()
                            let tools = try await client.listTools()
                            let instructions = await client.instructions
                            return .connected(name: name, client: client, tools: tools, instructions: instructions)
                        } catch {
                            await client.close()
                            throw error
                        }
                    } catch {
                        NSLog("[Susurro] MCP server '%@' failed to connect: %@", name, error.localizedDescription)
                        return .failed(name: name, message: error.localizedDescription)
                    }
                }
            }
            for await outcome in group {
                outcomes.append(outcome)
            }
        }

        if Task.isCancelled {
            for outcome in outcomes {
                if case .connected(_, let client, _, _) = outcome {
                    await client.close()
                }
            }
            return MCPHub(clients: [:], tools: [], serverInstructions: [], failures: [])
        }

        // Order deterministically by server name so tool lists and prompts stay stable.
        var clientsByName: [String: MCPClient] = [:]
        var toolsByServer: [String: [MCPTool]] = [:]
        var instructionsByServer: [String: String] = [:]
        var failuresByServer: [String: String] = [:]

        for outcome in outcomes {
            switch outcome {
            case .connected(let name, let client, let tools, let instructions):
                clientsByName[name] = client
                toolsByServer[name] = tools
                if let instructions { instructionsByServer[name] = instructions }
            case .failed(let name, let message):
                failuresByServer[name] = message
            }
        }

        var usedNames = Set<String>()
        var boundTools: [BoundTool] = []
        var serverInstructions: [ServerInstruction] = []
        var failures: [ConnectionFailure] = []

        for name in sortedNames {
            if let message = failuresByServer[name] {
                failures.append(ConnectionFailure(serverName: name, message: message))
                continue
            }
            if let instructions = instructionsByServer[name] {
                serverInstructions.append(ServerInstruction(serverName: name, instructions: instructions))
            }
            for tool in toolsByServer[name] ?? [] {
                let wire = wireName(server: name, tool: tool.name, used: &usedNames)
                boundTools.append(BoundTool(wireName: wire, serverName: name, tool: tool))
            }
        }

        return MCPHub(clients: clientsByName, tools: boundTools,
                      serverInstructions: serverInstructions, failures: failures)
    }

    func callTool(wireName: String, argumentsJSON: String) async -> String {
        guard let target = dispatchTable[wireName],
              let client = clients[target.serverName]
        else {
            return "Error: herramienta desconocida '\(wireName)'"
        }

        let arguments: JSONValue
        let trimmed = argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            arguments = .object([:])
        } else {
            do {
                let decoded = try JSONValue.decode(from: Data(trimmed.utf8))
                guard decoded.objectValue != nil else {
                    return "Error: los argumentos de '\(wireName)' deben ser un objeto JSON"
                }
                arguments = decoded
            } catch {
                return "Error: argumentos JSON inválidos para '\(wireName)': \(error.localizedDescription)"
            }
        }

        do {
            let result = try await client.callTool(name: target.toolName, arguments: arguments)
            return result.isError ? "Error: \(result.text)" : result.text
        } catch {
            NSLog("[Susurro] MCP tool '%@' failed: %@", wireName, error.localizedDescription)
            return "Error: \(error.localizedDescription)"
        }
    }

    func closeAll() async {
        for client in clients.values {
            await client.close()
        }
    }

    /// Produces an OpenAI/Gemini/Groq-safe function name (`^[A-Za-z0-9_-]{1,64}$`), unique across servers.
    static func wireName(server: String, tool: String, used: inout Set<String>) -> String {
        let raw = "mcp__\(sanitizeIdentifier(server))__\(sanitizeIdentifier(tool))"
        let base = String(raw.prefix(64))
        if used.insert(base).inserted { return base }
        for index in 2...999 {
            let suffix = "_\(index)"
            let candidate = String(base.prefix(64 - suffix.count)) + suffix
            if used.insert(candidate).inserted { return candidate }
        }
        let fallback = "mcp_\(used.count)"
        used.insert(fallback)
        return fallback
    }

    private static func sanitizeIdentifier(_ text: String) -> String {
        let mapped = text.unicodeScalars.map { scalar -> Character in
            let isAllowed = (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_" || scalar == "-"
            return isAllowed ? Character(scalar) : "_"
        }
        return mapped.isEmpty ? "mcp" : String(mapped)
    }

    private static func makeTransport(for config: MCPServerConfig,
                                      environment: [String: String],
                                      session: URLSession) throws -> any MCPTransport {
        switch config.transport {
        case .stdio(let command, let args, let extraEnv):
            guard let executable = ClaudeCodeCLI.resolveExecutable(command, environment: environment) else {
                throw MCPError.executableNotFound(command)
            }
            var mergedEnv = ClaudeCodeCLI.processEnvironment(configDir: nil, base: environment)
            for (key, value) in extraEnv { mergedEnv[key] = value }
            return try MCPStdioTransport(executable: executable, arguments: args, environment: mergedEnv)
        case .http(let url, let headers):
            return MCPHTTPTransport(url: url, headers: headers, session: session)
        case .unsupported(let kind):
            throw MCPError.unsupportedTransport(kind)
        }
    }
}

// MARK: - Pipe Buffer Helpers

private final class LockedLineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ chunk: Data) -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(chunk)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            var slice = buffer[..<newline]
            if slice.last == UInt8(ascii: "\r") { slice = slice.dropLast() }
            lines.append(Data(slice))
            buffer.removeSubrange(...newline)
        }
        return lines
    }

    func flush() -> Data? {
        lock.lock()
        defer { lock.unlock() }
        guard !buffer.isEmpty else { return nil }
        let trailing = buffer
        buffer.removeAll()
        return trailing
    }
}

private final class LockedTailBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int
    private var data = Data()

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        data.append(chunk)
        if data.count > maxBytes {
            data.removeFirst(data.count - maxBytes)
        }
    }

    var string: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}
