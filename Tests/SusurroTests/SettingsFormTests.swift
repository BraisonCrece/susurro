import XCTest
@testable import Susurro

final class SettingsFormTests: XCTestCase {
    private let saved = Config(groqApiKey: "gsk_saved", openRouterApiKey: "", transcriptionModel: "whisper-large-v3",
                               cleanupModel: Config.defaultCleanupModel, languages: ["es"],
                               systemPrompt: "Edita el dictado.", useCursorContext: true,
                               paragraphsInLongDictations: true, dictionary: ["Claude"],
                               corrections: ["clod": "Claude"], technicalApps: ["com.apple.Terminal"])

    func testAnUntouchedFormGivesBackTheSavedConfig() {
        XCTAssertEqual(SettingsForm(saved).applied(to: saved), saved)
    }

    func testValuesAreTrimmedAndEmptyModelsFallBackToTheirDefaults() {
        var form = SettingsForm(saved)
        form.groqApiKey = " gsk_new\n"
        form.transcriptionModel = "  "
        form.cleanupModel = ""
        form.commandModel = " openai/gpt-oss-20b "

        let config = form.applied(to: saved)
        XCTAssertEqual(config.groqApiKey, "gsk_new")
        XCTAssertEqual(config.transcriptionModel, Config.defaultTranscriptionModel)
        XCTAssertEqual(config.cleanupModel, LLMProvider.groq.defaultCleanupModel)
        XCTAssertEqual(config.commandModel, "openai/gpt-oss-20b")
    }

    func testWhatTheFormDoesNotEditIsKept() {
        var form = SettingsForm(saved)
        form.useCursorContext = false
        let config = form.applied(to: saved)
        XCTAssertEqual(config.systemPrompt, saved.systemPrompt)
        XCTAssertEqual(config.corrections, saved.corrections)
        XCTAssertEqual(config.technicalApps, saved.technicalApps)
        XCTAssertFalse(config.useCursorContext)
    }

    func testPausingMediaWhileListeningCanBeTurnedOff() {
        var form = SettingsForm(saved)
        XCTAssertTrue(form.pauseMediaWhileListening)
        form.pauseMediaWhileListening = false
        XCTAssertFalse(form.applied(to: saved).pauseMediaWhileListening)
    }

    func testAnEmptyGroqKeyKeepsTheSavedOne() {
        var form = SettingsForm(saved)
        form.groqApiKey = "   "
        XCTAssertEqual(form.applied(to: saved).groqApiKey, "gsk_saved")
    }

    func testThePlaceholderKeyShowsAsAnEmptyField() {
        var placeholder = saved
        placeholder.groqApiKey = "gsk_REPLACE_ME"
        XCTAssertEqual(SettingsForm(placeholder).groqApiKey, "")
    }

    func testOpenRouterWithoutAKeyWaitsAndTheSavedProviderStays() {
        var form = SettingsForm(saved)
        form.cleanupProvider = .openRouter
        form.commandProvider = .openRouter

        let config = form.applied(to: saved)
        XCTAssertEqual(config.cleanupProvider, .groq)
        XCTAssertEqual(config.cleanupModel, saved.cleanupModel)
        XCTAssertEqual(config.commandProvider, .groq)
        XCTAssertEqual(config.commandModel, saved.commandModel)
    }

    func testOpenRouterAppliesOnceItHasAKey() {
        var form = SettingsForm(saved)
        form.cleanupProvider = .openRouter
        form.openRouterApiKey = " sk-or-key "

        let config = form.applied(to: saved)
        XCTAssertEqual(config.openRouterApiKey, "sk-or-key")
        XCTAssertEqual(config.cleanupProvider, .openRouter)
        XCTAssertEqual(config.cleanupModel, Config.defaultOpenRouterCleanupModel)
        XCTAssertEqual(config.cleanupReasoningEffort, .minimal)
        XCTAssertEqual(config.commandProvider, .groq)
    }

    func testTheOpenRouterKeyInUseCannotBeEmptied() {
        var inUse = saved
        inUse.openRouterApiKey = "sk-or-saved"
        inUse.commandProvider = .openRouter
        inUse.commandModel = Config.defaultOpenRouterModel
        var form = SettingsForm(inUse)
        form.openRouterApiKey = ""

        let config = form.applied(to: inUse)
        XCTAssertEqual(config.openRouterApiKey, "sk-or-saved")
        XCTAssertEqual(config.commandProvider, .openRouter)
    }

    func testTheOpenRouterKeyIsRemovedOnceNothingUsesIt() {
        var inUse = saved
        inUse.openRouterApiKey = "sk-or-saved"
        var form = SettingsForm(inUse)
        form.openRouterApiKey = ""
        XCTAssertEqual(form.applied(to: inUse).openRouterApiKey, "")
    }

    func testSwitchingProviderSwapsADefaultModelForTheNewDefault() {
        var form = SettingsForm(saved)
        form.cleanupProvider = .openRouter
        XCTAssertEqual(form.cleanupModel, Config.defaultOpenRouterCleanupModel)
        XCTAssertEqual(form.cleanupReasoningEffort, .minimal)
        form.commandModel = ""
        form.commandProvider = .openRouter
        XCTAssertEqual(form.commandModel, Config.defaultOpenRouterModel)
    }

    func testSwitchingProviderKeepsAModelTheUserChose() {
        var form = SettingsForm(saved)
        form.cleanupModel = "meta-llama/llama-4"
        form.cleanupProvider = .openRouter
        XCTAssertEqual(form.cleanupModel, "meta-llama/llama-4")
        XCTAssertNil(form.cleanupReasoningEffort)
    }

    func testCleanupPresetSwitchesBetweenQwenGeminiAndCustom() {
        var withOpenRouter = saved
        withOpenRouter.openRouterApiKey = "sk-or-key"
        var form = SettingsForm(withOpenRouter)
        XCTAssertEqual(form.cleanupPreset, .qwenGroq)

        let before = form
        form.cleanupPreset = .geminiOpenRouter
        XCTAssertFalse(form.differsOnlyInText(from: before))
        let gemini = form.applied(to: withOpenRouter)
        XCTAssertEqual(gemini.cleanupProvider, .openRouter)
        XCTAssertEqual(gemini.cleanupModel, Config.defaultOpenRouterCleanupModel)
        XCTAssertEqual(gemini.cleanupReasoningEffort, .minimal)
        XCTAssertEqual(SettingsForm(gemini).cleanupPreset, .geminiOpenRouter)

        form.cleanupPreset = .qwenGroq
        let qwen = form.applied(to: gemini)
        XCTAssertEqual(qwen.cleanupProvider, .groq)
        XCTAssertEqual(qwen.cleanupModel, Config.defaultCleanupModel)
        XCTAssertNil(qwen.cleanupReasoningEffort)

        form.cleanupPreset = .custom
        form.cleanupModel = "openai/gpt-oss-120b"
        let custom = form.applied(to: qwen)
        XCTAssertEqual(SettingsForm(custom).cleanupPreset, .custom)
    }

    func testGeminiPresetWaitsForOpenRouterKeyBeforeApplying() {
        var form = SettingsForm(saved)
        form.cleanupPreset = .geminiOpenRouter
        let waiting = form.applied(to: saved)
        XCTAssertEqual(waiting.cleanupProvider, .groq)
        XCTAssertEqual(waiting.cleanupModel, saved.cleanupModel)
        XCTAssertNil(waiting.cleanupReasoningEffort)

        form.openRouterApiKey = "sk-or-key"
        let ready = form.applied(to: saved)
        XCTAssertEqual(ready.cleanupProvider, .openRouter)
        XCTAssertEqual(ready.cleanupModel, Config.defaultOpenRouterCleanupModel)
        XCTAssertEqual(ready.cleanupReasoningEffort, .minimal)
    }

    func testASelectionLimitBelowOneMeansNoLimit() {
        var form = SettingsForm(saved)
        form.maxCommandSelection = 0
        XCTAssertNil(form.applied(to: saved).maxCommandSelectionCharacters)
        form.maxCommandSelection = 4000
        XCTAssertEqual(form.applied(to: saved).maxCommandSelectionCharacters, 4000)
    }

    func testTypingIsTextOnlyAndAToggleIsNot() {
        let form = SettingsForm(saved)
        var typed = form
        typed.groqApiKey += "x"
        typed.cleanupModel += "x"
        XCTAssertTrue(typed.differsOnlyInText(from: form))

        var toggled = form
        toggled.paragraphsInLongDictations.toggle()
        XCTAssertFalse(toggled.differsOnlyInText(from: form))

        var listed = form
        listed.languages.append("gl")
        XCTAssertFalse(listed.differsOnlyInText(from: form))
    }

    func testClaudeCodeProviderAppliesWithoutApiKeyAndSwapsToItsDefaults() {
        var form = SettingsForm(saved)
        form.commandProvider = .claudeCode
        XCTAssertEqual(form.commandModel, Config.defaultClaudeCodeCommandModel)

        form.cleanupPreset = .custom
        form.cleanupProvider = .claudeCode
        XCTAssertEqual(form.cleanupModel, Config.defaultClaudeCodeCleanupModel)
        XCTAssertNil(form.cleanupReasoningEffort)

        form.claudeConfigDir = "  ~/.config/susurro/claude  "
        form.claudeBinaryPath = "  /usr/local/bin/claude  "
        let applied = form.applied(to: saved)
        XCTAssertEqual(applied.commandProvider, .claudeCode)
        XCTAssertEqual(applied.commandModel, Config.defaultClaudeCodeCommandModel)
        XCTAssertEqual(applied.cleanupProvider, .claudeCode)
        XCTAssertEqual(applied.cleanupModel, Config.defaultClaudeCodeCleanupModel)
        XCTAssertEqual(applied.claudeConfigDir, "~/.config/susurro/claude")
        XCTAssertEqual(applied.claudeBinaryPath, "/usr/local/bin/claude")
        XCTAssertEqual(form.claudeConfigChoice, .dedicated)
    }

    func testSwitchingProviderSwapsCuratedModelsAndResetsUnsupportedEfforts() {
        var form = SettingsForm(saved)
        form.commandModel = "openai/gpt-oss-120b"
        form.commandReasoningEffort = .minimal
        form.commandProvider = .claudeCode
        XCTAssertEqual(form.commandModel, Config.defaultClaudeCodeCommandModel)
        XCTAssertNil(form.commandReasoningEffort)

        form.commandReasoningEffort = .max
        XCTAssertEqual(form.applied(to: saved).commandReasoningEffort, .max)

        form.commandProvider = .groq
        XCTAssertEqual(form.commandModel, Config.defaultCleanupModel)
        XCTAssertNil(form.commandReasoningEffort)
    }

    func testMCPServersApplyAndSaveImmediately() {
        var form = SettingsForm(saved)
        let mlog = MCPServerConfig(type: "stdio", command: "/opt/homebrew/bin/mlog", args: ["mcp"])
        form.mcpServers["mlog"] = mlog

        XCTAssertFalse(form.differsOnlyInText(from: SettingsForm(saved)))
        XCTAssertEqual(form.applied(to: saved).mcpServers, ["mlog": mlog])
    }
}
