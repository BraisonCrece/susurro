import Foundation

/// Errors from invoking the local `claude` CLI.
enum ClaudeCodeError: LocalizedError, Equatable, Sendable {
    case binaryNotFound
    case notLoggedIn
    case processFailed(Int32, String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .binaryNotFound:
            return "No se encontró el CLI de Claude Code"
        case .notLoggedIn:
            return "Inicia sesión en Claude Code desde Ajustes"
        case .processFailed(_, let detail):
            return Self.friendlyFailure(detail)
        case .emptyResponse:
            return "Claude Code devolvió una respuesta vacía"
        }
    }

    static func classifyFailure(exitCode: Int32, message: String) -> ClaudeCodeError {
        let lower = message.lowercased()
        let authMarkers = ["not logged in", "please run /login", "claude auth login",
                           "authentication", "oauth", "token expired", "unauthorized", "invalid api key"]
        if authMarkers.contains(where: { lower.contains($0) }) {
            return .notLoggedIn
        }
        return .processFailed(exitCode, message.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func friendlyFailure(_ detail: String) -> String {
        let lower = detail.lowercased()
        if lower.contains("rate limit") || lower.contains("quota") || lower.contains("overloaded") {
            return "Límite de Claude Code alcanzado"
        }
        let firstLine = detail
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let firstLine else { return "Claude Code falló" }
        let clipped = firstLine.count > 120 ? String(firstLine.prefix(120)) + "…" : firstLine
        return "Claude Code falló: \(clipped)"
    }
}

/// Account metadata returned by `claude auth status`.
struct ClaudeAuthStatus: Equatable, Sendable, Decodable {
    let loggedIn: Bool
    let email: String?
    let orgName: String?
    let subscriptionType: String?
    let authMethod: String?
    let configDirectory: String?

    var displayAccount: String {
        let who = email?.nonEmpty ?? "Sesión activa"
        guard let plan = subscriptionType?.nonEmpty else { return who }
        let label = plan.prefix(1).uppercased() + plan.dropFirst()
        return "\(who) · \(label)"
    }

    static func decode(from data: Data) -> ClaudeAuthStatus? {
        guard let slice = jsonObjectSlice(in: data) else { return nil }
        return try? JSONDecoder().decode(ClaudeAuthStatus.self, from: slice)
    }

    private static func jsonObjectSlice(in data: Data) -> Data? {
        guard let start = data.firstIndex(of: UInt8(ascii: "{")),
              let end = data.lastIndex(of: UInt8(ascii: "}")),
              start < end
        else { return nil }
        return data[start...end]
    }
}

/// Live authentication state shown in Settings › Modelos › Claude Code.
enum ClaudeAuthCheck: Equatable, Sendable {
    case binaryMissing
    case signedIn(ClaudeAuthStatus)
    case signedOut
    case error(String)
}

/// Pure helpers for locating `claude` / `mlog`, building process environments and argv, and
/// reading configured MCP servers from `.claude.json`.
enum ClaudeCodeCLI {
    static func resolveBinary(configured: String,
                              environment: [String: String] = ProcessInfo.processInfo.environment,
                              fileManager: FileManager = .default) -> URL? {
        let home = homeDirectory(in: environment)
        let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let expanded = expandTilde(trimmed, home: home)
            return fileManager.isExecutableFile(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
        }
        let candidates = [
            "\(home)/.local/bin/claude",
            "/opt/homebrew/bin/claude",
            "/usr/local/bin/claude",
            "\(home)/.npm-global/bin/claude",
        ] + pathEntries(in: environment).map { "\($0)/claude" }
        return firstExecutable(in: candidates, fileManager: fileManager)
    }

    static func resolveMLogBinary(environment: [String: String] = ProcessInfo.processInfo.environment,
                                  fileManager: FileManager = .default) -> URL? {
        let home = homeDirectory(in: environment)
        let candidates = [
            "\(home)/go/bin/mlog",
            "/opt/homebrew/bin/mlog",
            "/usr/local/bin/mlog",
            "\(home)/.local/bin/mlog",
        ] + pathEntries(in: environment).map { "\($0)/mlog" }
        return firstExecutable(in: candidates, fileManager: fileManager)
    }

    /// Resolves an arbitrary executable command (path, `~/...`, or bare binary name) against
    /// the enriched GUI PATH.
    static func resolveExecutable(_ command: String,
                                  environment: [String: String] = ProcessInfo.processInfo.environment,
                                  fileManager: FileManager = .default) -> URL? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let home = homeDirectory(in: environment)
        if trimmed.contains("/") || trimmed.hasPrefix("~") {
            let expanded = expandTilde(trimmed, home: home)
            return fileManager.isExecutableFile(atPath: expanded) ? URL(fileURLWithPath: expanded) : nil
        }
        let enriched = processEnvironment(configDir: nil, base: environment)
        let candidates = pathEntries(in: enriched).map { "\($0)/\(trimmed)" }
        return firstExecutable(in: candidates, fileManager: fileManager)
    }

    static func expandedConfigDir(_ raw: String,
                                  environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return URL(fileURLWithPath: expandTilde(trimmed, home: homeDirectory(in: environment)), isDirectory: true)
    }

    /// Builds a child environment suitable for launching `claude` from a GUI `.app` bundle
    /// (which inherits a minimal PATH from Finder/Spotlight).
    static func processEnvironment(configDir: URL?,
                                   base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        let home = homeDirectory(in: base)
        let extraPaths = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/go/bin",
            "\(home)/.cargo/bin",
        ]
        var seen = Set<String>()
        let merged = (extraPaths + pathEntries(in: base)).filter { !$0.isEmpty && seen.insert($0).inserted }
        env["PATH"] = merged.joined(separator: ":")
        // Strip nested-session guards in case Susurro was launched from a Claude Code shell.
        env.removeValue(forKey: "CLAUDECODE")
        env.removeValue(forKey: "CLAUDE_CODE_ENTRYPOINT")
        if let configDir {
            env["CLAUDE_CONFIG_DIR"] = configDir.path
        } else {
            env.removeValue(forKey: "CLAUDE_CONFIG_DIR")
        }
        return env
    }

    /// Reads the MCP server names registered in `$CLAUDE_CONFIG_DIR/.claude.json` (or `~/.claude.json`).
    static func readMCPServerNames(configDir: URL?,
                                   environment: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        let home = homeDirectory(in: environment)
        let file = (configDir ?? URL(fileURLWithPath: home, isDirectory: true))
            .appendingPathComponent(".claude.json")
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let servers = json["mcpServers"] as? [String: Any]
        else { return [] }
        return servers.keys.sorted()
    }

    static func commandArguments(model: String, systemPrompt: String?, resumeSessionID: String?,
                                 permissionMode: ClaudePermissionMode,
                                 reasoningEffort: ReasoningEffort? = nil) -> [String] {
        var args = [
            "-p",
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose",
            "--permission-mode", permissionMode.rawValue,
        ]
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedModel.isEmpty {
            args += ["--model", trimmedModel]
        }
        if let effort = reasoningEffort {
            args += ["--effort", claudeEffortFlag(effort)]
        }
        if let resumeSessionID, !resumeSessionID.isEmpty {
            args += ["--resume", resumeSessionID]
        } else if let systemPrompt, !systemPrompt.isEmpty {
            args += ["--append-system-prompt", systemPrompt]
        }
        return args
    }

    static func cleanupArguments(model: String, systemPrompt: String,
                                 reasoningEffort: ReasoningEffort?) -> [String] {
        var args = [
            "-p",
            "--output-format", "json",
            "--tools", "",
            "--strict-mcp-config",
            "--mcp-config", #"{"mcpServers":{}}"#,
            "--no-session-persistence",
            "--system-prompt", systemPrompt,
        ]
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedModel.isEmpty {
            args += ["--model", trimmedModel]
        }
        if let effort = reasoningEffort {
            args += ["--effort", claudeEffortFlag(effort)]
        }
        return args
    }

    private static func claudeEffortFlag(_ effort: ReasoningEffort) -> String {
        effort == .minimal ? "low" : effort.rawValue
    }

    static func homeDirectory(in environment: [String: String]) -> String {
        environment["HOME"]?.nonEmpty ?? NSHomeDirectory()
    }

    private static func expandTilde(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + String(path.dropFirst()) }
        return path
    }

    private static func pathEntries(in environment: [String: String]) -> [String] {
        (environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private static func firstExecutable(in candidates: [String], fileManager: FileManager) -> URL? {
        var seen = Set<String>()
        for path in candidates where seen.insert(path).inserted {
            if fileManager.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }
}

/// Incremental events parsed from `claude -p --output-format stream-json --include-partial-messages --verbose`.
enum ClaudeStreamEvent: Equatable, Sendable {
    case sessionID(String)
    case textDelta(String)
    case toolStarted(name: String)
    case turnEnded(stopReason: String?)
    case result(text: String, sessionID: String?, isError: Bool)
}

/// Stateful NDJSON line parser for Claude Code's `stream-json` output. Pure and UI-free.
struct ClaudeStreamParser: Sendable {
    private var emittedSessionID = false

    mutating func parseLine(_ data: Data) -> [ClaudeStreamEvent] {
        guard !data.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String
        else { return [] }

        var events: [ClaudeStreamEvent] = []
        if let sid = json["session_id"] as? String, !sid.isEmpty, !emittedSessionID {
            emittedSessionID = true
            events.append(.sessionID(sid))
        }

        switch type {
        case "stream_event":
            // Ignore subagent stream events; only top-level assistant turns drive Susurro's UI.
            if let parent = json["parent_tool_use_id"], !(parent is NSNull) {
                return events
            }
            guard let inner = json["event"] as? [String: Any],
                  let eventType = inner["type"] as? String
            else { return events }
            switch eventType {
            case "content_block_start":
                if let block = inner["content_block"] as? [String: Any],
                   block["type"] as? String == "tool_use" {
                    events.append(.toolStarted(name: block["name"] as? String ?? ""))
                }
            case "content_block_delta":
                if let delta = inner["delta"] as? [String: Any],
                   delta["type"] as? String == "text_delta",
                   let text = delta["text"] as? String,
                   !text.isEmpty {
                    events.append(.textDelta(text))
                }
            case "message_delta":
                let stopReason = (inner["delta"] as? [String: Any])?["stop_reason"] as? String
                events.append(.turnEnded(stopReason: stopReason))
            default:
                break
            }
        case "result":
            let isError = json["is_error"] as? Bool ?? false
            let sid = json["session_id"] as? String
            let text: String
            if let resultText = json["result"] as? String, !resultText.isEmpty {
                text = resultText
            } else if let errors = json["errors"] as? [String], !errors.isEmpty {
                text = errors.joined(separator: "; ")
            } else {
                text = ""
            }
            events.append(.result(text: text, sessionID: sid, isError: isError))
        default:
            break
        }
        return events
    }
}

/// Runs `claude` CLI locally for Command Mode streaming, Dictation cleanup, and account setup.
struct ClaudeCodeClient: Sendable {
    let config: Config
    let environment: [String: String]

    init(config: Config, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.config = config
        self.environment = environment
    }

    func streamCommand(system: String?, prompt: String, model: String,
                       resumeSessionID: String?,
                       reasoningEffort: ReasoningEffort? = nil) -> AsyncThrowingStream<ClaudeStreamEvent, Error> {
        let config = self.config
        let baseEnv = self.environment
        return AsyncThrowingStream { continuation in
            let activeProcess = LockedProcess()
            let work = Task.detached(priority: .userInitiated) {
                do {
                    guard let binary = ClaudeCodeCLI.resolveBinary(configured: config.claudeBinaryPath,
                                                                   environment: baseEnv) else {
                        throw ClaudeCodeError.binaryNotFound
                    }
                    let configDir = ClaudeCodeCLI.expandedConfigDir(config.claudeConfigDir, environment: baseEnv)
                    if let configDir {
                        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
                    }
                    let env = ClaudeCodeCLI.processEnvironment(configDir: configDir, base: baseEnv)
                    let args = ClaudeCodeCLI.commandArguments(model: model, systemPrompt: system,
                                                              resumeSessionID: resumeSessionID,
                                                              permissionMode: config.claudePermissionMode,
                                                              reasoningEffort: reasoningEffort)
                    try Self.runStreamingProcess(binary: binary, arguments: args, environment: env,
                                                 stdinText: prompt, activeProcess: activeProcess,
                                                 continuation: continuation)
                } catch is CancellationError {
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                activeProcess.terminateIfRunning()
                work.cancel()
            }
        }
    }

    func cleanup(system: String, transcript: String, model: String,
                 reasoningEffort: ReasoningEffort?) async throws -> String {
        guard let binary = ClaudeCodeCLI.resolveBinary(configured: config.claudeBinaryPath,
                                                       environment: environment) else {
            throw ClaudeCodeError.binaryNotFound
        }
        let configDir = ClaudeCodeCLI.expandedConfigDir(config.claudeConfigDir, environment: environment)
        if let configDir {
            try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        }
        let env = ClaudeCodeCLI.processEnvironment(configDir: configDir, base: environment)
        let args = ClaudeCodeCLI.cleanupArguments(model: model, systemPrompt: system,
                                                  reasoningEffort: reasoningEffort)
        let input = "<transcript>\n\(transcript)\n</transcript>"
        let output = try await Self.runBufferedProcess(binary: binary, arguments: args,
                                                       environment: env, stdinText: input)
        if let parsed = Self.parseCleanupResult(from: output.stdout) {
            if parsed.isError {
                throw ClaudeCodeError.classifyFailure(exitCode: output.status, message: parsed.text)
            }
            guard !parsed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ClaudeCodeError.emptyResponse
            }
            return parsed.text
        }
        if output.status != 0 {
            let errText = output.stderrString.nonEmpty ?? output.stdoutString
            throw ClaudeCodeError.classifyFailure(exitCode: output.status, message: errText)
        }
        let fallback = output.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fallback.isEmpty else { throw ClaudeCodeError.emptyResponse }
        return fallback
    }

    // MARK: - Auth & MCP management for Settings

    static func checkAuthStatus(config: Config,
                                environment: [String: String] = ProcessInfo.processInfo.environment) async -> ClaudeAuthCheck {
        guard let binary = ClaudeCodeCLI.resolveBinary(configured: config.claudeBinaryPath,
                                                       environment: environment) else {
            return .binaryMissing
        }
        let configDir = ClaudeCodeCLI.expandedConfigDir(config.claudeConfigDir, environment: environment)
        let env = ClaudeCodeCLI.processEnvironment(configDir: configDir, base: environment)
        do {
            let output = try await runBufferedProcess(binary: binary, arguments: ["auth", "status"],
                                                      environment: env, stdinText: nil, timeout: .seconds(10))
            if let status = ClaudeAuthStatus.decode(from: output.stdout) {
                return status.loggedIn ? .signedIn(status) : .signedOut
            }
            if output.status != 0 {
                let msg = output.stderrString.nonEmpty ?? output.stdoutString
                if case .notLoggedIn = ClaudeCodeError.classifyFailure(exitCode: output.status, message: msg) {
                    return .signedOut
                }
                return .error(msg.nonEmpty ?? "No se pudo comprobar la sesión")
            }
            return .signedOut
        } catch {
            return .error(error.localizedDescription)
        }
    }

    static func signIn(config: Config,
                       environment: [String: String] = ProcessInfo.processInfo.environment) async throws -> ClaudeAuthStatus {
        guard let binary = ClaudeCodeCLI.resolveBinary(configured: config.claudeBinaryPath,
                                                       environment: environment) else {
            throw ClaudeCodeError.binaryNotFound
        }
        let configDir = ClaudeCodeCLI.expandedConfigDir(config.claudeConfigDir, environment: environment)
        if let configDir {
            try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        }
        let env = ClaudeCodeCLI.processEnvironment(configDir: configDir, base: environment)
        let output = try await runBufferedProcess(binary: binary, arguments: ["auth", "login", "--claudeai"],
                                                  environment: env, stdinText: nil)
        guard output.status == 0 else {
            let msg = output.stderrString.nonEmpty ?? output.stdoutString
            throw ClaudeCodeError.classifyFailure(exitCode: output.status, message: msg)
        }
        switch await checkAuthStatus(config: config, environment: environment) {
        case .signedIn(let status): return status
        case .signedOut: throw ClaudeCodeError.notLoggedIn
        case .binaryMissing: throw ClaudeCodeError.binaryNotFound
        case .error(let msg): throw ClaudeCodeError.processFailed(1, msg)
        }
    }

    static func signOut(config: Config,
                        environment: [String: String] = ProcessInfo.processInfo.environment) async throws {
        guard let binary = ClaudeCodeCLI.resolveBinary(configured: config.claudeBinaryPath,
                                                       environment: environment) else {
            throw ClaudeCodeError.binaryNotFound
        }
        let configDir = ClaudeCodeCLI.expandedConfigDir(config.claudeConfigDir, environment: environment)
        let env = ClaudeCodeCLI.processEnvironment(configDir: configDir, base: environment)
        let output = try await runBufferedProcess(binary: binary, arguments: ["auth", "logout"],
                                                  environment: env, stdinText: nil)
        guard output.status == 0 else {
            let msg = output.stderrString.nonEmpty ?? output.stdoutString
            throw ClaudeCodeError.classifyFailure(exitCode: output.status, message: msg)
        }
    }

    static func connectMLog(config: Config,
                            environment: [String: String] = ProcessInfo.processInfo.environment) async throws {
        guard let claude = ClaudeCodeCLI.resolveBinary(configured: config.claudeBinaryPath,
                                                       environment: environment) else {
            throw ClaudeCodeError.binaryNotFound
        }
        guard let mlog = ClaudeCodeCLI.resolveMLogBinary(environment: environment) else {
            throw ClaudeCodeError.processFailed(1, "No se encontró el binario mlog")
        }
        let configDir = ClaudeCodeCLI.expandedConfigDir(config.claudeConfigDir, environment: environment)
        if let configDir {
            try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        }
        let env = ClaudeCodeCLI.processEnvironment(configDir: configDir, base: environment)
        let args = ["mcp", "add", "--scope", "user", "mlog", "--", mlog.path, "mcp"]
        let output = try await runBufferedProcess(binary: claude, arguments: args,
                                                  environment: env, stdinText: nil, timeout: .seconds(15))
        guard output.status == 0 else {
            let msg = output.stderrString.nonEmpty ?? output.stdoutString
            throw ClaudeCodeError.processFailed(output.status, msg)
        }
    }

    // MARK: - Process plumbing

    private struct BufferedOutput: Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data

        var stdoutString: String { String(decoding: stdout, as: UTF8.self) }
        var stderrString: String { String(decoding: stderr, as: UTF8.self) }
    }

    private static func makeProcess(binary: URL, arguments: [String], environment: [String: String]) -> Process {
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: ClaudeCodeCLI.homeDirectory(in: environment),
                                          isDirectory: true)
        return process
    }

    private static func runStreamingProcess(
        binary: URL, arguments: [String], environment: [String: String], stdinText: String,
        activeProcess: LockedProcess,
        continuation: AsyncThrowingStream<ClaudeStreamEvent, Error>.Continuation
    ) throws {
        let process = makeProcess(binary: binary, arguments: arguments, environment: environment)
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stderrBox = LockedData()
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                stderrBox.append(chunk)
            }
        }

        try process.run()
        activeProcess.set(process)
        defer {
            activeProcess.clear()
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            if process.isRunning { process.terminate() }
        }

        // Write prompt on stdin and close immediately so `claude -p` sees EOF.
        let inputData = Data(stdinText.utf8)
        if !inputData.isEmpty {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: inputData)
        }
        try? stdinPipe.fileHandleForWriting.close()

        var parser = ClaudeStreamParser()
        var buffer = Data()
        var sawErrorResult = false
        let reader = stdoutPipe.fileHandleForReading

        while !Task.isCancelled {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                var line = buffer[..<nl]
                if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
                buffer.removeSubrange(...nl)
                for event in parser.parseLine(Data(line)) {
                    if case .result(_, _, let isError) = event, isError { sawErrorResult = true }
                    continuation.yield(event)
                }
            }
        }

        if Task.isCancelled {
            process.terminate()
            continuation.finish()
            return
        }

        if !buffer.isEmpty {
            for event in parser.parseLine(buffer) {
                if case .result(_, _, let isError) = event, isError { sawErrorResult = true }
                continuation.yield(event)
            }
        }

        process.waitUntilExit()
        // Drain any remaining bytes on stderr after exit.
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        let remainingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        if !remainingErr.isEmpty { stderrBox.append(remainingErr) }

        if process.terminationStatus != 0 && !sawErrorResult {
            let stderrText = String(decoding: stderrBox.snapshot(), as: UTF8.self)
            throw ClaudeCodeError.classifyFailure(exitCode: process.terminationStatus, message: stderrText)
        }
        continuation.finish()
    }

    private static func runBufferedProcess(
        binary: URL, arguments: [String], environment: [String: String],
        stdinText: String?, timeout: Duration? = nil
    ) async throws -> BufferedOutput {
        let process = makeProcess(binary: binary, arguments: arguments, environment: environment)
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutBox = LockedData()
        let stderrBox = LockedData()
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { stdoutBox.append(chunk) }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil } else { stderrBox.append(chunk) }
        }

        let timeoutTask: Task<Void, Never>? = timeout.map { limit in
            Task.detached {
                try? await Task.sleep(for: limit)
                if !Task.isCancelled && process.isRunning {
                    process.terminate()
                }
            }
        }

        return try await withTaskCancellationHandler {
            let status: Int32 = try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { proc in
                    continuation.resume(returning: proc.terminationStatus)
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                    return
                }
                if let stdinText, !stdinText.isEmpty {
                    try? stdinPipe.fileHandleForWriting.write(contentsOf: Data(stdinText.utf8))
                }
                try? stdinPipe.fileHandleForWriting.close()
            }
            timeoutTask?.cancel()
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            let tailOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let tailErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            if !tailOut.isEmpty { stdoutBox.append(tailOut) }
            if !tailErr.isEmpty { stderrBox.append(tailErr) }
            try Task.checkCancellation()
            return BufferedOutput(status: status, stdout: stdoutBox.snapshot(), stderr: stderrBox.snapshot())
        } onCancel: {
            timeoutTask?.cancel()
            if process.isRunning { process.terminate() }
        }
    }

    static func parseCleanupResult(from data: Data) -> (text: String, isError: Bool)? {
        // `--output-format json` emits a single JSON object, possibly after stray lines.
        if let parsed = decodeResultObject(data) { return parsed }
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            if let parsed = decodeResultObject(Data(line)) { return parsed }
        }
        return nil
    }

    private static func decodeResultObject(_ data: Data) -> (text: String, isError: Bool)? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let isError = json["is_error"] as? Bool ?? false
        if let result = json["result"] as? String {
            return (result, isError)
        }
        if let errors = json["errors"] as? [String], !errors.isEmpty {
            return (errors.joined(separator: "; "), true)
        }
        return nil
    }
}

private final class LockedProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func set(_ proc: Process) {
        lock.lock()
        if cancelled {
            lock.unlock()
            if proc.isRunning { proc.terminate() }
            return
        }
        process = proc
        lock.unlock()
    }

    func clear() {
        lock.lock()
        process = nil
        lock.unlock()
    }

    func terminateIfRunning() {
        lock.lock()
        cancelled = true
        let proc = process
        lock.unlock()
        if let proc, proc.isRunning { proc.terminate() }
    }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        lock.unlock()
    }

    func snapshot() -> Data {
        lock.lock()
        let copy = data
        lock.unlock()
        return copy
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
