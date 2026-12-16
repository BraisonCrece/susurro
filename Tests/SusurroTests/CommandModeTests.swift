import AppKit
import XCTest
@testable import Susurro

final class CommandModeTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 4_000)

    // MARK: - Selection validation

    func testSelectionValidationRejectsEmptyOrWhitespaceOnly() {
        XCTAssertEqual(SelectionReader.validate(nil, maxCharacters: nil), .none)
        XCTAssertEqual(SelectionReader.validate("", maxCharacters: nil), .none)
        XCTAssertEqual(SelectionReader.validate("   \n\t  ", maxCharacters: nil), .none)
    }

    func testSelectionValidationAllowsAnyLengthWhenUnlimitedOrZero() {
        let long = String(repeating: "a", count: 50_000)
        XCTAssertEqual(SelectionReader.validate(long, maxCharacters: nil),
                       .selected(CommandSelection(text: long, format: .plainText)))
        XCTAssertEqual(SelectionReader.validate(long, maxCharacters: 0),
                       .selected(CommandSelection(text: long, format: .plainText)))
        XCTAssertEqual(SelectionReader.validate(long, maxCharacters: -10),
                       .selected(CommandSelection(text: long, format: .plainText)))
    }

    func testSelectionValidationEnforcesConfiguredCharacterLimit() {
        XCTAssertEqual(SelectionReader.validate("12345", maxCharacters: 5),
                       .selected(CommandSelection(text: "12345", format: .plainText)))
        XCTAssertEqual(SelectionReader.validate("123456", maxCharacters: 5), .tooLong(limit: 5))
    }

    // MARK: - Clipboard fallback

    @MainActor
    func testClipboardFallbackReadsSelectionAndRestoresPreviousClipboard() async {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.local.susurro.command.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("original clipboard", forType: .string)

        let result = await SelectionReader.captureViaClipboard(
            on: pasteboard,
            maxCharacters: nil,
            timeout: 0.1,
            pollInterval: 0.005
        ) {
            pasteboard.clearContents()
            pasteboard.setString("texto seleccionado", forType: .string)
        }

        XCTAssertEqual(result, .selected(CommandSelection(text: "texto seleccionado", format: .plainText)))
        XCTAssertEqual(pasteboard.string(forType: .string), "original clipboard")
    }

    @MainActor
    func testClipboardFallbackReturnsNoneAndPreservesClipboardWhenNothingWasCopied() async {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.local.susurro.command.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("original clipboard", forType: .string)

        let result = await SelectionReader.captureViaClipboard(
            on: pasteboard,
            maxCharacters: nil,
            timeout: 0.03,
            pollInterval: 0.005
        ) {}

        XCTAssertEqual(result, .none)
        XCTAssertEqual(pasteboard.string(forType: .string), "original clipboard")
    }

    @MainActor
    func testClipboardFallbackEnforcesLimitAndStillRestoresClipboard() async {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.local.susurro.command.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("original clipboard", forType: .string)

        let result = await SelectionReader.captureViaClipboard(
            on: pasteboard,
            maxCharacters: 5,
            timeout: 0.1,
            pollInterval: 0.005
        ) {
            pasteboard.clearContents()
            pasteboard.setString("demasiado largo", forType: .string)
        }

        XCTAssertEqual(result, .tooLong(limit: 5))
        XCTAssertEqual(pasteboard.string(forType: .string), "original clipboard")
    }

    @MainActor
    func testClipboardFallbackWaitsForPhysicalModifiersToClearBeforeCopying() async {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.local.susurro.command.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("original clipboard", forType: .string)

        var checks = 0
        var copiedWithModifiersDown = false
        let result = await SelectionReader.captureViaClipboard(
            on: pasteboard,
            maxCharacters: nil,
            timeout: 0.1,
            modifierWaitTimeout: 0.2,
            pollInterval: 0.005,
            modifiersHeld: {
                checks += 1
                return checks < 3
            }
        ) {
            copiedWithModifiersDown = checks < 3
            pasteboard.clearContents()
            pasteboard.setString("copiado limpio", forType: .string)
        }

        XCTAssertFalse(copiedWithModifiersDown)
        XCTAssertGreaterThanOrEqual(checks, 3)
        XCTAssertEqual(result, .selected(CommandSelection(text: "copiado limpio", format: .plainText)))
        XCTAssertEqual(pasteboard.string(forType: .string), "original clipboard")
    }

    // MARK: - Command prompt & output normalization

    func testCommandMessageWrapsTheSelectionAndTheInstruction() {
        let user = PromptBuilder.commandUserMessage(instruction: "tradúcelo al inglés",
                                                    selection: "Hola mundo")

        XCTAssertEqual(user, """
        <selected_text>
        Hola mundo
        </selected_text>

        <instruction>
        tradúcelo al inglés
        </instruction>
        """)
    }

    func testCommandOutputNormalizationStripsOuterNewlinesButKeepsIndentation() {
        XCTAssertNil(DictationPipeline.normalizeCommandOutput(""))
        XCTAssertNil(DictationPipeline.normalizeCommandOutput("   \n\t  "))
        XCTAssertEqual(DictationPipeline.normalizeCommandOutput("\nHello world\n"), "Hello world")
        XCTAssertEqual(DictationPipeline.normalizeCommandOutput("\n    let x = 1\n    let y = 2\n"),
                       "    let x = 1\n    let y = 2")
    }

    // MARK: - Config persistence

    func testMaxCommandSelectionLimitDefaultsToUnlimitedAndPersistsWhenSet() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("susurro-command-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let previousHome = getenv("HOME").map { String(cString: $0) }
        setenv("HOME", scratch.path, 1)
        defer {
            if let previousHome { setenv("HOME", previousHome, 1) } else { unsetenv("HOME") }
        }

        var config = Config.load()
        XCTAssertNil(config.maxCommandSelectionCharacters)
        try config.save()
        let rawDefault = try String(contentsOf: Config.configURL, encoding: .utf8)
        XCTAssertFalse(rawDefault.contains("maxCommandSelectionCharacters"))

        config.maxCommandSelectionCharacters = 12_000
        try config.save()
        XCTAssertEqual(Config.load().maxCommandSelectionCharacters, 12_000)

        config.maxCommandSelectionCharacters = 0
        try config.save()
        XCTAssertNil(Config.load().maxCommandSelectionCharacters)
    }

    func testProviderAndModelSettingsDefaultToGroqAndPersistOpenRouterIndependently() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("susurro-provider-config-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let previousHome = getenv("HOME").map { String(cString: $0) }
        let previousOpenRouterKey = getenv("OPENROUTER_API_KEY").map { String(cString: $0) }
        setenv("HOME", scratch.path, 1)
        unsetenv("OPENROUTER_API_KEY")
        defer {
            if let previousHome { setenv("HOME", previousHome, 1) } else { unsetenv("HOME") }
            if let previousOpenRouterKey { setenv("OPENROUTER_API_KEY", previousOpenRouterKey, 1) } else { unsetenv("OPENROUTER_API_KEY") }
        }

        var config = Config.load()
        XCTAssertEqual(config.cleanupProvider, .groq)
        XCTAssertEqual(config.cleanupModel, Config.defaultCleanupModel)
        XCTAssertEqual(config.commandProvider, .groq)
        XCTAssertEqual(config.commandModel, Config.defaultCleanupModel)
        XCTAssertEqual(config.openRouterApiKey, "")
        XCTAssertFalse(config.hasOpenRouterKey)

        try config.save()
        let rawDefault = try String(contentsOf: Config.configURL, encoding: .utf8)
        XCTAssertFalse(rawDefault.contains("openRouterApiKey"))
        XCTAssertFalse(rawDefault.contains("cleanupProvider"))
        XCTAssertFalse(rawDefault.contains("commandProvider"))
        XCTAssertFalse(rawDefault.contains("commandModel"))

        // Configure OpenRouter only for Command Mode with its default model.
        config.openRouterApiKey = "sk-or-v1-test-key"
        config.commandProvider = .openRouter
        config.commandModel = LLMProvider.openRouter.defaultCommandModel
        try config.save()

        let reloadedDefaultOR = Config.load()
        XCTAssertEqual(reloadedDefaultOR.openRouterApiKey, "sk-or-v1-test-key")
        XCTAssertTrue(reloadedDefaultOR.hasOpenRouterKey)
        XCTAssertEqual(reloadedDefaultOR.cleanupProvider, .groq)
        XCTAssertEqual(reloadedDefaultOR.cleanupModel, Config.defaultCleanupModel)
        XCTAssertEqual(reloadedDefaultOR.commandProvider, .openRouter)
        XCTAssertEqual(reloadedDefaultOR.commandModel, Config.defaultOpenRouterModel)

        // Configure independent custom OpenRouter models for both cleanup and command mode.
        config.cleanupProvider = .openRouter
        config.cleanupModel = "deepseek/deepseek-v4.1-flash-1017"
        config.cleanupReasoningEffort = .minimal
        config.commandModel = "openai/gpt-6-luna"
        try config.save()

        let reloadedCustom = Config.load()
        XCTAssertEqual(reloadedCustom.cleanupProvider, .openRouter)
        XCTAssertEqual(reloadedCustom.cleanupModel, "deepseek/deepseek-v4.1-flash-1017")
        XCTAssertEqual(reloadedCustom.cleanupReasoningEffort, .minimal)
        XCTAssertEqual(reloadedCustom.commandProvider, .openRouter)
        XCTAssertEqual(reloadedCustom.commandModel, "openai/gpt-6-luna")
    }

    func testChatRequestRoutesToGroqOrOpenRouterAndChecksApiKey() throws {
        var config = Config.load()
        config.groqApiKey = "gsk_test_key"
        config.openRouterApiKey = ""

        let clientWithoutOR = GroqClient(config: config)
        let groqRequest = try clientWithoutOR.makeChatRequest(
            provider: .groq,
            model: "openai/gpt-oss-120b",
            system: "sys",
            user: "usr"
        )
        XCTAssertEqual(groqRequest.url?.absoluteString, "https://api.groq.com/openai/v1/chat/completions")
        XCTAssertEqual(groqRequest.value(forHTTPHeaderField: "Authorization"), "Bearer gsk_test_key")
        XCTAssertNil(groqRequest.value(forHTTPHeaderField: "X-Title"))

        XCTAssertThrowsError(try clientWithoutOR.makeChatRequest(
            provider: .openRouter,
            model: "anthropic/claude-haiku-5.5",
            system: "sys",
            user: "usr"
        )) { error in
            XCTAssertEqual(error as? GroqClient.ClientError, .missingApiKey(.openRouter))
        }

        config.openRouterApiKey = "sk-or-v1-secret"
        let clientWithOR = GroqClient(config: config)
        let openRouterRequest = try clientWithOR.makeChatRequest(
            provider: .openRouter,
            model: "anthropic/claude-haiku-5.5",
            system: "sys",
            user: "usr"
        )
        XCTAssertEqual(openRouterRequest.url?.absoluteString, "https://openrouter.ai/api/v1/chat/completions")
        XCTAssertEqual(openRouterRequest.value(forHTTPHeaderField: "Authorization"), "Bearer sk-or-v1-secret")
        XCTAssertEqual(openRouterRequest.value(forHTTPHeaderField: "X-Title"), "Susurro")

        let body = try XCTUnwrap(openRouterRequest.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "anthropic/claude-haiku-5.5")
        XCTAssertNil(json["reasoning"])
        XCTAssertNil(json["reasoning_effort"])

        let openRouterMinimal = try clientWithOR.makeChatRequest(
            provider: .openRouter,
            model: "google/gemini-3.8-flash:nitro",
            system: "sys",
            user: "usr",
            reasoningEffort: .minimal
        )
        let orJson = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(openRouterMinimal.httpBody)) as? [String: Any])
        let reasoning = try XCTUnwrap(orJson["reasoning"] as? [String: String])
        XCTAssertEqual(reasoning["effort"], "minimal")
        XCTAssertNil(orJson["reasoning_effort"])

        let groqLow = try clientWithOR.makeChatRequest(
            provider: .groq,
            model: "openai/gpt-oss-120b",
            system: "sys",
            user: "usr",
            reasoningEffort: .low
        )
        let groqJson = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(groqLow.httpBody)) as? [String: Any])
        XCTAssertEqual(groqJson["reasoning_effort"] as? String, "low")
        XCTAssertNil(groqJson["reasoning"])
    }

    // MARK: - Gesture & Session in command mode

    func testCommandGestureSupportsHoldTapCancelAndIgnoresOtherInputDuringHold() {
        var gesture = DictationGesture()
        XCTAssertEqual(gesture.trigger(mode: .command, pressed: true, at: start), .press(.command))
        gesture.noticeOtherInput()
        XCTAssertEqual(gesture.trigger(mode: .command, pressed: false, at: start + 0.5), .release)

        XCTAssertEqual(gesture.trigger(mode: .command, pressed: true, at: start + 1), .press(.command))
        XCTAssertEqual(gesture.trigger(mode: .command, pressed: false, at: start + 1.15), .latch)
        XCTAssertNil(gesture.trigger(mode: .dictation, pressed: true, at: start + 1.5))
        XCTAssertEqual(gesture.cancelKey(pressed: true), .cancel)
        XCTAssertNil(gesture.cancelKey(pressed: false))
    }

    func testCommandSessionRejectsWithoutEnteringProcessing() {
        var session = DictationSession()
        XCTAssertEqual(session.handle(.press(.command)), [.startMicrophone(.command)])
        _ = session.handle(.microphoneStarted(.command))
        XCTAssertEqual(session.state, .holding(.command))
        XCTAssertEqual(session.handle(.release), [.stopRecording(.command)])

        let effects = session.handle(.reject("Selecciona texto primero"))
        XCTAssertEqual(session.state, .failed("Selecciona texto primero"))
        XCTAssertTrue(effects.contains(.endGesture))
        XCTAssertTrue(effects.contains(.present(.failed("Selecciona texto primero"))))
    }

    func testCommandSessionCanRejectBeforeRecordingStarts() {
        var session = DictationSession()
        let effects = session.handle(.reject("Campo protegido"))
        XCTAssertEqual(session.state, .failed("Campo protegido"))
        XCTAssertTrue(effects.contains(.endGesture))
        XCTAssertTrue(effects.contains(.present(.failed("Campo protegido"))))
    }

    // MARK: - Pill states & layout

    func testCommandPillStatesHaveTheirOwnLabelsAndPosesInsideTheDrop() {
        XCTAssertEqual(PillState.commandHolding.accessibilityLabel, "Modo comando")
        XCTAssertEqual(PillState.commandHandsFree.accessibilityLabel, "Modo comando en manos libres")
        XCTAssertTrue(PillState.commandHolding.isListening)
        XCTAssertTrue(PillState.commandHandsFree.isListening)

        let layout = PillLayout(scale: 2)
        let holdingPose = layout.pose(of: PillScene(state: .commandHolding))
        XCTAssertTrue(holdingPose.isCommand)
        XCTAssertEqual(holdingPose.commandSign.opacity, 1)
        XCTAssertEqual(holdingPose.recordingDot.opacity, 0)
        XCTAssertEqual(holdingPose.lock.opacity, 0)
        XCTAssertTrue(holdingPose.drop.contains(holdingPose.commandSign.frame))

        let handsFreePose = layout.pose(of: PillScene(state: .commandHandsFree))
        XCTAssertTrue(handsFreePose.isCommand)
        XCTAssertEqual(handsFreePose.commandSign.opacity, 0)
        XCTAssertEqual(handsFreePose.recordingDot.opacity, 0)
        XCTAssertEqual(handsFreePose.lock.opacity, 1)
        XCTAssertTrue(handsFreePose.drop.contains(handsFreePose.lock.frame))
    }
}
