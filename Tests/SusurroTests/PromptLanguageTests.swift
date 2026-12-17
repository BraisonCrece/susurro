import XCTest
@testable import Susurro

final class PromptLanguageTests: XCTestCase {
    func testMatchesEnglishNamesAndCodesCaseInsensitively() {
        XCTAssertTrue(DictationLanguage.matches("Spanish", in: ["es", "en"]))
        XCTAssertTrue(DictationLanguage.matches("spanish", in: ["es", "en"]))
        XCTAssertTrue(DictationLanguage.matches("  English  ", in: ["es", "en"]))
        XCTAssertTrue(DictationLanguage.matches("es", in: ["es", "en"]))
        XCTAssertTrue(DictationLanguage.matches("EN", in: ["es", "en"]))
        XCTAssertTrue(DictationLanguage.matches("Galician", in: ["es", "gl", "en"]))
    }

    func testRejectsUnlistedOrBlankLanguages() {
        XCTAssertFalse(DictationLanguage.matches("Galician", in: ["es", "en"]))
        XCTAssertFalse(DictationLanguage.matches("Portuguese", in: ["es", "en"]))
        XCTAssertFalse(DictationLanguage.matches("Portuguese", in: ["es", "gl", "en"]))
        XCTAssertFalse(DictationLanguage.matches("", in: ["es", "en"]))
        XCTAssertFalse(DictationLanguage.matches("   ", in: ["es", "en"]))
    }

    func testMultiLanguagePromptWithoutGalicianHasNoHardcodedGalicianExamples() {
        for detected in [nil, "Spanish"] {
            let prompt = systemPrompt(languages: ["es", "en"], detectedLanguage: detected)
            XCTAssertTrue(prompt.contains("Allowed output languages (in order of preference): Spanish, English"))
            XCTAssertTrue(prompt.contains("NEVER translate between Spanish and English"))
            XCTAssertTrue(prompt.contains("unlisted-language parts"))
            XCTAssertFalse(prompt.contains("mañá"))
            XCTAssertFalse(prompt.contains("tiñamos"))
            XCTAssertFalse(prompt.contains("unha"))
            XCTAssertFalse(prompt.contains("Galician"))
        }
    }

    func testUnlistedDetectedLanguageIsFlaggedAsNotAllowed() {
        let prompt = systemPrompt(languages: ["es", "en"], detectedLanguage: "Galician")
        XCTAssertTrue(prompt.contains("detected \"Galician\", which is NOT allowed (allowed: Spanish, English)"))
        XCTAssertTrue(prompt.contains("Do NOT output Galician"))
        XCTAssertTrue(prompt.contains("do NOT translate any phrase already in Spanish or English"))
    }

    func testListedDetectedLanguageIsNotFlaggedAsUnlisted() {
        let prompt = systemPrompt(languages: ["es", "gl", "en"], detectedLanguage: "Galician")
        XCTAssertTrue(prompt.contains("Spanish, Galician, English"))
        XCTAssertTrue(prompt.contains("labeled this transcript \"Galician\""))
        XCTAssertFalse(prompt.contains("NOT allowed"))

        let unlistedPrompt = systemPrompt(languages: ["es", "gl", "en"], detectedLanguage: "Portuguese")
        XCTAssertTrue(unlistedPrompt.contains("detected \"Portuguese\", which is NOT allowed"))
        XCTAssertTrue(unlistedPrompt.contains("Do NOT output Portuguese"))
        XCTAssertTrue(unlistedPrompt.contains("Spanish, Galician, or English"))
    }

    func testSingleLanguagePromptUsesSingleLanguagePhrasingAndFlagsUnlistedDetection() {
        let prompt = systemPrompt(languages: ["es"], detectedLanguage: "Galician")
        XCTAssertTrue(prompt.contains("Output language: Spanish only"))
        XCTAssertFalse(prompt.contains("Code-switching between"))
        XCTAssertTrue(prompt.contains("detected \"Galician\", which is NOT allowed (allowed: Spanish)"))
        XCTAssertTrue(prompt.contains("Do NOT output Galician"))
    }

    func testEmptyLanguagesOmitsLanguageBlockEvenWhenDetectedLanguageIsPresent() {
        let prompt = systemPrompt(languages: [], detectedLanguage: "Galician")
        XCTAssertEqual(prompt, Config.defaultSystemPrompt)
        XCTAssertFalse(prompt.contains("Galician"))
    }

    private func systemPrompt(languages: [String], detectedLanguage: String?) -> String {
        let config = Config(groqApiKey: "", transcriptionModel: "", cleanupModel: "",
                            languages: languages, systemPrompt: Config.defaultSystemPrompt,
                            useCursorContext: true, paragraphsInLongDictations: true,
                            dictionary: [], corrections: [:], technicalApps: [])
        return PromptBuilder.systemPrompt(config: config, context: nil, technical: false,
                                          layout: .asDictated, detectedLanguage: detectedLanguage)
    }
}
