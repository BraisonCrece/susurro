import Foundation
import XCTest
@testable import Susurro

final class ClaudeCodeTests: XCTestCase {
    // MARK: - Config persistence

    func testClaudeCodeProviderPersistsWithIndependentCleanupAndCommandDefaults() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("susurro-claude-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let previousHome = getenv("HOME").map { String(cString: $0) }
        setenv("HOME", scratch.path, 1)
        defer {
            if let previousHome { setenv("HOME", previousHome, 1) } else { unsetenv("HOME") }
        }

        var config = Config.load()
        XCTAssertEqual(config.claudeBinaryPath, "")
        XCTAssertEqual(config.claudeConfigDir, "")
        XCTAssertEqual(config.claudePermissionMode, .bypassPermissions)

        config.cleanupProvider = .claudeCode
        config.cleanupModel = LLMProvider.claudeCode.defaultCleanupModel
        config.commandProvider = .claudeCode
        config.commandModel = LLMProvider.claudeCode.defaultCommandModel
        config.commandReasoningEffort = .high
        config.claudeConfigDir = Config.defaultDedicatedClaudeConfigDir.path
        config.claudeBinaryPath = "/usr/local/bin/claude"
        config.claudePermissionMode = .dontAsk
        try config.save()

        let reloaded = Config.load()
        XCTAssertEqual(reloaded.cleanupProvider, .claudeCode)
        XCTAssertEqual(reloaded.cleanupModel, Config.defaultClaudeCodeCleanupModel)
        XCTAssertEqual(reloaded.commandProvider, .claudeCode)
        XCTAssertEqual(reloaded.commandModel, Config.defaultClaudeCodeCommandModel)
        XCTAssertEqual(reloaded.commandReasoningEffort, .high)
        XCTAssertEqual(reloaded.claudeConfigDir, Config.defaultDedicatedClaudeConfigDir.path)
        XCTAssertEqual(reloaded.claudeBinaryPath, "/usr/local/bin/claude")
        XCTAssertEqual(reloaded.claudePermissionMode, .dontAsk)
    }

    // MARK: - CLI discovery, environment & arguments

    func testBinaryResolutionHonorsExplicitPathAndFallsBackToStandardPaths() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("susurro-claude-bin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let localBin = scratch.appendingPathComponent(".local/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: localBin, withIntermediateDirectories: true)
        let fakeClaude = localBin.appendingPathComponent("claude")
        try "#!/bin/sh\necho ok\n".write(to: fakeClaude, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeClaude.path)

        let env = ["HOME": scratch.path, "PATH": "/usr/bin:/bin"]
        XCTAssertEqual(ClaudeCodeCLI.resolveBinary(configured: "", environment: env)?.path, fakeClaude.path)
        XCTAssertEqual(ClaudeCodeCLI.resolveBinary(configured: "~/.local/bin/claude", environment: env)?.path,
                       fakeClaude.path)
        XCTAssertNil(ClaudeCodeCLI.resolveBinary(configured: "\(scratch.path)/does-not-exist", environment: env))
    }

    func testProcessEnvironmentEnrichesPathSetsConfigDirAndStripsNestedSessionVars() {
        let customDir = URL(fileURLWithPath: "/tmp/custom-claude", isDirectory: true)
        let base = [
            "HOME": "/Users/tester",
            "PATH": "/usr/bin:/bin",
            "CLAUDECODE": "1",
            "CLAUDE_CODE_ENTRYPOINT": "cli",
            "CLAUDE_CONFIG_DIR": "/old/dir",
        ]

        let withDir = ClaudeCodeCLI.processEnvironment(configDir: customDir, base: base)
        XCTAssertEqual(withDir["CLAUDE_CONFIG_DIR"], "/tmp/custom-claude")
        XCTAssertNil(withDir["CLAUDECODE"])
        XCTAssertNil(withDir["CLAUDE_CODE_ENTRYPOINT"])
        let pathParts = (withDir["PATH"] ?? "").split(separator: ":").map(String.init)
        XCTAssertTrue(pathParts.contains("/Users/tester/.local/bin"))
        XCTAssertTrue(pathParts.contains("/opt/homebrew/bin"))
        XCTAssertTrue(pathParts.contains("/Users/tester/go/bin"))

        let standard = ClaudeCodeCLI.processEnvironment(configDir: nil, base: base)
        XCTAssertNil(standard["CLAUDE_CONFIG_DIR"])
    }

    func testReadMCPServerNamesReadsDedicatedOrDefaultClaudeJSON() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("susurro-claude-mcp-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        XCTAssertEqual(ClaudeCodeCLI.readMCPServerNames(configDir: scratch), [])

        let json = #"{"mcpServers":{"mlog":{"command":"/usr/local/bin/mlog","args":["mcp"]},"engram":{"command":"engram"}}}"#
        try json.write(to: scratch.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(ClaudeCodeCLI.readMCPServerNames(configDir: scratch), ["engram", "mlog"])
    }

    func testCommandAndCleanupArgumentsMatchExpectedCLIFlags() {
        let firstTurn = ClaudeCodeCLI.commandArguments(model: "sonnet", systemPrompt: "SYS",
                                                       resumeSessionID: nil, permissionMode: .bypassPermissions,
                                                       reasoningEffort: .xhigh)
        XCTAssertEqual(firstTurn, [
            "-p", "--output-format", "stream-json", "--include-partial-messages", "--verbose",
            "--permission-mode", "bypassPermissions", "--model", "sonnet", "--effort", "xhigh",
            "--append-system-prompt", "SYS",
        ])

        let resumed = ClaudeCodeCLI.commandArguments(model: "opus", systemPrompt: "IGNORED",
                                                     resumeSessionID: "sess-123", permissionMode: .dontAsk,
                                                     reasoningEffort: .max)
        XCTAssertEqual(resumed, [
            "-p", "--output-format", "stream-json", "--include-partial-messages", "--verbose",
            "--permission-mode", "dontAsk", "--model", "opus", "--effort", "max", "--resume", "sess-123",
        ])

        XCTAssertEqual(LLMProvider.groq.supportedEfforts, [.minimal, .low, .medium, .high])
        XCTAssertEqual(LLMProvider.openRouter.supportedEfforts, [.minimal, .low, .medium, .high, .xhigh])
        XCTAssertEqual(LLMProvider.claudeCode.supportedEfforts, [.low, .medium, .high, .xhigh, .max])
        XCTAssertTrue(LLMProvider.claudeCode.containsCuratedModel("sonnet"))
        XCTAssertTrue(LLMProvider.groq.containsCuratedModel("openai/gpt-oss-120b"))
        XCTAssertTrue(LLMProvider.openRouter.containsCuratedModel("google/gemini-3.8-flash:nitro"))

        let cleanup = ClaudeCodeCLI.cleanupArguments(model: "haiku", systemPrompt: "CLEAN", reasoningEffort: .minimal)
        XCTAssertEqual(cleanup, [
            "-p", "--output-format", "json", "--tools", "", "--strict-mcp-config",
            "--mcp-config", #"{"mcpServers":{}}"#, "--no-session-persistence",
            "--system-prompt", "CLEAN", "--model", "haiku", "--effort", "low",
        ])
    }

    // MARK: - Auth status decoding

    func testAuthStatusDecodesLoggedInLoggedOutAndNoisyOutput() {
        let loggedIn = Data("""
        warning: something
        {"loggedIn":true,"email":"brais@personal.example","subscriptionType":"max","authMethod":"claude.ai"}
        """.utf8)
        let status = ClaudeAuthStatus.decode(from: loggedIn)
        XCTAssertEqual(status?.loggedIn, true)
        XCTAssertEqual(status?.displayAccount, "brais@personal.example · Max")

        let loggedOut = Data(#"{"loggedIn":false,"authMethod":"none"}"#.utf8)
        XCTAssertEqual(ClaudeAuthStatus.decode(from: loggedOut)?.loggedIn, false)
        XCTAssertNil(ClaudeAuthStatus.decode(from: Data("not json".utf8)))
    }

    // MARK: - NDJSON stream parser

    func testStreamParserExtractsSessionDeltasToolsTurnsAndResultWhileIgnoringSubagents() {
        var parser = ClaudeStreamParser()
        let lines = [
            #"{"type":"system","subtype":"init","session_id":"s-1"}"#,
            #"{"type":"stream_event","session_id":"s-1","parent_tool_use_id":null,"event":{"type":"content_block_start","index":0,"content_block":{"type":"tool_use","name":"mcp__mlog__list_tasks"}}}"#,
            #"{"type":"stream_event","session_id":"s-1","parent_tool_use_id":"sub-1","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ignored subagent"}}}"#,
            #"{"type":"stream_event","session_id":"s-1","parent_tool_use_id":null,"event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"DONE\n#42 → Hecha"}}}"#,
            #"{"type":"stream_event","session_id":"s-1","parent_tool_use_id":null,"event":{"type":"message_delta","delta":{"stop_reason":"end_turn"}}}"#,
            #"{"type":"rate_limit_event","rate_limit_info":{}}"#,
            #"{"type":"result","is_error":false,"session_id":"s-1","result":"DONE\n#42 → Hecha"}"#,
        ]

        let events = lines.flatMap { parser.parseLine(Data($0.utf8)) }
        XCTAssertEqual(events, [
            .sessionID("s-1"),
            .toolStarted(name: "mcp__mlog__list_tasks"),
            .textDelta("DONE\n#42 → Hecha"),
            .turnEnded(stopReason: "end_turn"),
            .result(text: "DONE\n#42 → Hecha", sessionID: "s-1", isError: false),
        ])
    }

    // MARK: - Subprocess client with stub script

    func testClientStreamsStubProcessAndPassesStdinAndCancelsCleanly() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("susurro-claude-stub-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        let capturedStdin = scratch.appendingPathComponent("stdin.txt")
        let stub = scratch.appendingPathComponent("claude-stub")
        try """
        #!/bin/sh
        cat > "\(capturedStdin.path)"
        printf '%s\\n' '{"type":"system","subtype":"init","session_id":"sess-42"}'
        printf '%s\\n' '{"type":"stream_event","session_id":"sess-42","parent_tool_use_id":null,"event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"DONE\\n#152 creada en whitebox"}}}'
        printf '%s\\n' '{"type":"result","is_error":false,"session_id":"sess-42","result":"DONE\\n#152 creada en whitebox"}'
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)

        var config = Config.load()
        config.claudeBinaryPath = stub.path
        let client = ClaudeCodeClient(config: config, environment: ["HOME": scratch.path, "PATH": "/usr/bin:/bin"])

        var received: [ClaudeStreamEvent] = []
        for try await event in client.streamCommand(system: "SYS", prompt: "crea tarea", model: "sonnet", resumeSessionID: nil) {
            received.append(event)
        }
        XCTAssertEqual(try String(contentsOf: capturedStdin, encoding: .utf8), "crea tarea")
        XCTAssertEqual(received, [
            .sessionID("sess-42"),
            .textDelta("DONE\n#152 creada en whitebox"),
            .result(text: "DONE\n#152 creada en whitebox", sessionID: "sess-42", isError: false),
        ])

        // Cancellation terminates a long-running child process promptly.
        let slowStub = scratch.appendingPathComponent("claude-slow")
        try """
        #!/bin/sh
        printf '%s\\n' '{"type":"system","subtype":"init","session_id":"sess-slow"}'
        sleep 30
        """.write(to: slowStub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slowStub.path)

        config.claudeBinaryPath = slowStub.path
        let slowClient = ClaudeCodeClient(config: config, environment: ["HOME": scratch.path, "PATH": "/usr/bin:/bin"])
        let gotInit = expectation(description: "received init")
        let consumer = Task {
            for try await event in slowClient.streamCommand(system: nil, prompt: "hi", model: "sonnet", resumeSessionID: nil) {
                if event == .sessionID("sess-slow") { gotInit.fulfill() }
            }
        }
        await fulfillment(of: [gotInit], timeout: 2)
        consumer.cancel()
        _ = try? await consumer.value
    }

    func testClientCleanupParsesJSONResultAndMapsAuthFailures() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("susurro-claude-cleanup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        let okStub = scratch.appendingPathComponent("claude-ok")
        try """
        #!/bin/sh
        cat >/dev/null
        echo '{"type":"result","is_error":false,"result":"Hola mundo."}'
        """.write(to: okStub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: okStub.path)

        var config = Config.load()
        config.claudeBinaryPath = okStub.path
        let okClient = ClaudeCodeClient(config: config, environment: ["HOME": scratch.path, "PATH": "/usr/bin:/bin"])
        let cleaned = try await okClient.cleanup(system: "SYS", transcript: "hola mundo", model: "haiku", reasoningEffort: nil)
        XCTAssertEqual(cleaned, "Hola mundo.")

        let authFailStub = scratch.appendingPathComponent("claude-auth-fail")
        try """
        #!/bin/sh
        cat >/dev/null
        echo "Not logged in. Please run /login" >&2
        exit 1
        """.write(to: authFailStub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: authFailStub.path)

        config.claudeBinaryPath = authFailStub.path
        let failClient = ClaudeCodeClient(config: config, environment: ["HOME": scratch.path, "PATH": "/usr/bin:/bin"])
        do {
            _ = try await failClient.cleanup(system: "SYS", transcript: "hola", model: "haiku", reasoningEffort: nil)
            XCTFail("expected notLoggedIn")
        } catch {
            XCTAssertEqual(error as? ClaudeCodeError, .notLoggedIn)
        }
    }

    // MARK: - CommandReply.Parser

    func testCommandReplyParserHandlesEveryMarkerAndScalarChunking() {
        let cases: [(reply: String, site: SelectionSite?, expected: [CommandReply.Event])] = [
            ("REPLACE\nHello world", .editable, [.mode(.replace), .text("Hello world")]),
            ("REPLACE\nHello world", .readOnly, [.mode(.answer), .text("Hello world")]),
            ("REPLACE\nHello world", nil, [.mode(.needsSelection)]),
            ("ANSWER\n**Dos** puntos", nil, [.mode(.answer), .text("**Dos** puntos")]),
            ("ANSWER:\n**Dos** puntos", nil, [.mode(.answer), .text("**Dos** puntos")]),
            ("REPLACE:\nHello world", .editable, [.mode(.replace), .text("Hello world")]),
            ("[ANSWER]:\nHola", nil, [.mode(.answer), .text("Hola")]),
            ("DONE\n#148 creada en whitebox", nil, [.mode(.done), .text("#148 creada en whitebox")]),
            ("DONE #42 → Hecha", nil, [.mode(.done), .text("#42 → Hecha")]),
            ("INSERT email.0", nil, [.mode(.insert(id: "email.0")), .text("email.0")]),
            ("NEEDS_SELECTION", nil, [.mode(.needsSelection)]),
            ("MISSING IBAN", nil, [.mode(.missing), .text("IBAN")]),
            ("REFUSE Sin permiso", nil, [.mode(.refuse), .text("Sin permiso")]),
        ]
        for (reply, site, expected) in cases {
            let scalars = reply.unicodeScalars.map(String.init)
            var parser = CommandReply.Parser(site: site)
            let raw = scalars.flatMap { parser.feed($0) } + parser.finish()
            XCTAssertEqual(mergeText(raw), expected, "failed for \(reply.debugDescription)")
        }
    }

    func testAMarkerClosedWithAColonStreamsTheAnswerAsItArrives() {
        var parser = CommandReply.Parser(site: .readOnly)
        XCTAssertEqual(parser.feed("ANSWER:"), [])
        XCTAssertEqual(parser.feed("\n**Kapital"), [.mode(.answer), .text("**Kapital")])
        XCTAssertEqual(parser.feed("maßnahmen**"), [.text("maßnahmen**")])
    }

    func testParserDiscardsPreToolNarrationAndFallsBackSafelyForUnmarkedFinalText() {
        var parser = CommandReply.Parser(site: .editable)
        XCTAssertEqual(parser.feed("Voy a mirar tus tareas en MLog..."), [])
        parser.resetForNewTurn()
        XCTAssertEqual(mergeText(parser.feed("DONE\n#42 → Hecha") + parser.finish()),
                       [.mode(.done), .text("#42 → Hecha")])

        var unmarked = CommandReply.Parser(site: .editable)
        XCTAssertEqual(unmarked.feed("Tienes dos tareas abiertas."), [])
        XCTAssertEqual(mergeText(unmarked.commitTurn()),
                       [.mode(.answer), .text("Tienes dos tareas abiertas.")])
    }

    // MARK: - CommandReply.Router

    func testRouterHandlesDoneInsertAnswerReplaceAndFailures() {
        var profile = Profile()
        profile.emails = [LabeledValue(label: "Trabajo", value: "brais@trabajo.example")]
        let catalog = DataCatalog(vault: Vault(profile: profile), locale: Locale(identifier: "es"))

        // DONE strips extra checkmark and quotes.
        var doneRouter = CommandReply.Router(catalog: catalog)
        XCTAssertEqual(doneRouter.handle(.sessionID("s-1")), [.rememberSession("s-1")])
        XCTAssertEqual(doneRouter.handle(.mode(.done)), [])
        XCTAssertEqual(doneRouter.handle(.text("✓ \"#148 creada en whitebox\"\nsegunda línea")), [])
        XCTAssertEqual(doneRouter.finish(), [.confirm("#148 creada en whitebox")])

        // INSERT validates ID locally.
        var insertRouter = CommandReply.Router(catalog: catalog)
        XCTAssertEqual(insertRouter.handle(.mode(.insert(id: "email.0"))), [])
        XCTAssertEqual(insertRouter.finish(), [.pasteSavedItem(id: "email.0")])

        var badInsert = CommandReply.Router(catalog: catalog)
        XCTAssertEqual(badInsert.handle(.mode(.insert(id: "iban.0"))), [])
        XCTAssertEqual(badInsert.finish(), [.refuse("No lo tengo guardado")])

        // Empty catalog asks to add saved data.
        let emptyCatalog = DataCatalog(vault: Vault(), locale: Locale(identifier: "es"))
        var missingEmpty = CommandReply.Router(catalog: emptyCatalog)
        XCTAssertEqual(missingEmpty.handle(.mode(.missing)), [])
        XCTAssertEqual(missingEmpty.handle(.text("IBAN")), [])
        XCTAssertEqual(missingEmpty.finish(), [.noSavedData])

        // Follow-up DONE still emits .confirm (session closes the open card).
        var followUpDone = CommandReply.Router(catalog: emptyCatalog, inOpenCard: true)
        XCTAssertEqual(followUpDone.handle(.mode(.done)), [])
        XCTAssertEqual(followUpDone.handle(.text("#58 → Hecha")), [])
        XCTAssertEqual(followUpDone.finish(), [.confirm("#58 → Hecha")])
    }

    // MARK: - Pipeline claudeReply

    func testPipelineClaudeReplyResetsOnToolStartAndUsesResultFallback() async throws {
        var config = Config.load()
        config.commandProvider = .claudeCode
        let pipeline = DictationPipeline(config: config)

        let stream = AsyncThrowingStream<ClaudeStreamEvent, Error> { continuation in
            continuation.yield(.sessionID("s-99"))
            continuation.yield(.textDelta("Buscando en MLog..."))
            continuation.yield(.toolStarted(name: "mcp__mlog__list_tasks"))
            continuation.yield(.result(text: "DONE\n#42 → Hecha", sessionID: "s-99", isError: false))
            continuation.finish()
        }

        var events: [CommandReply.Event] = []
        for try await event in pipeline.claudeReply(site: nil, events: stream) {
            events.append(event)
        }
        XCTAssertEqual(mergeText(events), [
            .sessionID("s-99"),
            .sessionID("s-99"),
            .mode(.done),
            .text("#42 → Hecha"),
        ])
    }

    // MARK: - Prompts

    func testClaudeCommandPromptIncludesDateMarkersAndNeverLeaksSavedValues() {
        var config = Config.load()
        config.dictionary = ["Whitebox", "MLog"]
        var profile = Profile()
        profile.givenName = "Brais"
        profile.emails = [LabeledValue(label: "Trabajo", value: "secreto@trabajo.example")]
        let catalog = DataCatalog(vault: Vault(profile: profile), locale: Locale(identifier: "es"))

        let editable = PromptBuilder.claudeCommandSystemPrompt(
            config: config, hasSelection: true, site: .editable, hasSavedItems: false,
            now: Date(timeIntervalSince1970: 1_765_976_400), timeZone: TimeZone(identifier: "Europe/Madrid")!
        )
        XCTAssertTrue(editable.contains("Europe/Madrid"))
        XCTAssertTrue(editable.contains("REPLACE"))
        XCTAssertTrue(editable.contains("DONE"))
        XCTAssertTrue(editable.contains("ANSWER"))
        XCTAssertTrue(editable.contains("Whitebox, MLog"))
        XCTAssertFalse(editable.contains("INSERT"))

        let noSelection = PromptBuilder.claudeCommandSystemPrompt(
            config: config, hasSelection: false, site: nil, hasSavedItems: true
        )
        XCTAssertFalse(noSelection.contains("REPLACE"))
        XCTAssertTrue(noSelection.contains("INSERT"))
        XCTAssertTrue(noSelection.contains("DONE"))

        let userMsg = PromptBuilder.claudeCommandUserMessage(instruction: "pon mi email del trabajo",
                                                             selection: nil, catalog: catalog)
        XCTAssertTrue(userMsg.contains("email.0: Email · Trabajo"))
        XCTAssertFalse(userMsg.contains("secreto@trabajo.example"))
        XCTAssertFalse(userMsg.contains("Brais"))
    }

    // MARK: - Helpers

    private func mergeText(_ events: [CommandReply.Event]) -> [CommandReply.Event] {
        events.reduce(into: []) { acc, event in
            if case .text(let more) = event, case .text(let prev)? = acc.last {
                acc[acc.count - 1] = .text(prev + more)
            } else {
                acc.append(event)
            }
        }
    }
}
