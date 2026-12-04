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
        XCTAssertEqual(config.cleanupModel, Config.defaultOpenRouterModel)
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
        XCTAssertEqual(form.cleanupModel, Config.defaultOpenRouterModel)
        form.commandModel = ""
        form.commandProvider = .openRouter
        XCTAssertEqual(form.commandModel, Config.defaultOpenRouterModel)
    }

    func testSwitchingProviderKeepsAModelTheUserChose() {
        var form = SettingsForm(saved)
        form.cleanupModel = "meta-llama/llama-4"
        form.cleanupProvider = .openRouter
        XCTAssertEqual(form.cleanupModel, "meta-llama/llama-4")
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
}
