import AppKit
import XCTest
@testable import Susurro

final class ParagraphsGateTests: XCTestCase {
    private let long = ParagraphsGateTests.words(50)

    func testALongDictationInAMultiLineFieldGetsParagraphs() {
        XCTAssertEqual(layout(for: long, field: .multiLine), .paragraphs)
    }

    func testFiftyWordsAreLongEnoughButFortyNineAreNot() {
        XCTAssertEqual(layout(for: Self.words(50)), .paragraphs)
        XCTAssertEqual(layout(for: Self.words(49)), .asDictated)
    }

    func testWordsAreCountedAcrossAnyWhitespace() {
        let spread = Self.words(50).replacingOccurrences(of: " ", with: " \n\t ")
        XCTAssertEqual(layout(for: "  \(spread)\n"), .paragraphs)
        XCTAssertEqual(layout(for: "  \(Self.words(49))   \n\n"), .asDictated)
    }

    func testTurnedOffInSettingsItStaysAsDictated() {
        XCTAssertEqual(layout(for: long, enabled: false), .asDictated)
    }

    func testASingleLineFieldKeepsItAsDictated() {
        XCTAssertEqual(layout(for: long, field: .singleLine), .asDictated)
    }

    func testAFieldOfUnknownKindGetsParagraphs() {
        XCTAssertEqual(layout(for: long, field: .unknown), .paragraphs)
    }

    private func layout(for transcript: String, enabled: Bool = true,
                        field: FieldKind = .unknown) -> TextLayout {
        Paragraphs.layout(for: transcript, enabled: enabled, field: field)
    }

    private static func words(_ count: Int) -> String {
        Array(repeating: "palabra", count: count).joined(separator: " ")
    }
}

final class FieldKindTests: XCTestCase {
    private typealias Role = NSAccessibility.Role
    private typealias Subrole = NSAccessibility.Subrole

    func testTextFieldsAndComboBoxesHoldASingleLine() {
        XCTAssertEqual(FieldKind(role: Role.textField.rawValue, subrole: nil), .singleLine)
        XCTAssertEqual(FieldKind(role: Role.comboBox.rawValue, subrole: nil), .singleLine)
    }

    func testASearchFieldHoldsASingleLine() {
        XCTAssertEqual(FieldKind(role: Role.textField.rawValue, subrole: Subrole.searchField.rawValue),
                       .singleLine)
        XCTAssertEqual(FieldKind(role: nil, subrole: Subrole.searchField.rawValue), .singleLine)
    }

    func testAPasswordFieldHoldsASingleLine() {
        XCTAssertEqual(FieldKind(role: Role.textField.rawValue, subrole: Subrole.secureTextField.rawValue),
                       .singleLine)
    }

    func testATextAreaHoldsSeveralLines() {
        XCTAssertEqual(FieldKind(role: Role.textArea.rawValue, subrole: nil), .multiLine)
    }

    func testAnyOtherRoleOrNoAccessibilityIsUnknown() {
        XCTAssertEqual(FieldKind(role: "AXWebArea", subrole: nil), .unknown)
        XCTAssertEqual(FieldKind(role: Role.group.rawValue, subrole: nil), .unknown)
        XCTAssertEqual(FieldKind(role: nil, subrole: nil), .unknown)
    }
}

final class ParagraphsPromptTests: XCTestCase {
    private let config = Config(groqApiKey: "", transcriptionModel: "", cleanupModel: "",
                                languages: [], systemPrompt: Config.defaultSystemPrompt,
                                useCursorContext: true, paragraphsInLongDictations: true,
                                dictionary: [], corrections: [:], technicalApps: [])

    func testParagraphsAddTheirBlockAfterTheUntouchedBaseRules() {
        let prompt = systemPrompt(layout: .paragraphs)
        XCTAssertTrue(prompt.hasPrefix(Config.defaultSystemPrompt))
        XCTAssertTrue(prompt.contains(PromptBuilder.paragraphsBlock))
    }

    func testATechnicalAppStillGetsParagraphs() {
        let prompt = PromptBuilder.systemPrompt(config: config, context: nil, technical: true, layout: .paragraphs)
        XCTAssertTrue(prompt.contains("Technical target"))
        XCTAssertTrue(prompt.contains(PromptBuilder.paragraphsBlock))
    }

    func testAsDictatedLeavesTheBlockOut() {
        XCTAssertFalse(systemPrompt(layout: .asDictated).contains(PromptBuilder.paragraphsBlock))
    }

    func testTheCursorContextStillComesAfterTheBlock() throws {
        let prompt = systemPrompt(layout: .paragraphs, context: "Hola equipo,")
        let block = try XCTUnwrap(prompt.range(of: PromptBuilder.paragraphsBlock))
        let context = try XCTUnwrap(prompt.range(of: "⟦Hola equipo,⟧"))
        XCTAssertLessThan(block.upperBound, context.lowerBound)
    }

    func testTheBlockAsksForBlankLinesAndForbidsTouchingTheWords() {
        let block = PromptBuilder.paragraphsBlock
        XCTAssertFalse(block.isEmpty)
        XCTAssertTrue(block.contains("blank line"))
        XCTAssertTrue(block.contains("Never add, drop, reorder or reword"))
    }

    private func systemPrompt(layout: TextLayout, context: String? = nil) -> String {
        PromptBuilder.systemPrompt(config: config, context: context, technical: false, layout: layout)
    }
}

final class ParagraphBreaksSurviveDeliveryTests: XCTestCase {
    func testTheLeadingSpaceKeepsTheBlankLineBetweenParagraphs() {
        XCTAssertEqual(DictationPipeline.applyingLeadingSpace(to: "Primera idea.\n\nSegunda idea.",
                                                             after: "Hola equipo."),
                       " Primera idea.\n\nSegunda idea.")
        XCTAssertEqual(DictationPipeline.applyingLeadingSpace(to: "Primera idea.\n\nSegunda idea.",
                                                             after: nil),
                       "Primera idea.\n\nSegunda idea.")
    }
}

final class ParagraphsSettingTests: XCTestCase {
    private struct ScratchHomeIgnored: Error {}

    private var home: URL!
    private var realHome: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        realHome = ProcessInfo.processInfo.environment["HOME"]
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("susurro-tests-\(UUID().uuidString)", isDirectory: true)
        setenv("HOME", home.path, 1)
        guard Config.configURL.path.hasPrefix(home.path) else { throw ScratchHomeIgnored() }
    }

    override func tearDownWithError() throws {
        if let realHome { setenv("HOME", realHome, 1) }
        try? FileManager.default.removeItem(at: home)
        try super.tearDownWithError()
    }

    func testItIsOnByDefault() {
        XCTAssertTrue(Config.load().paragraphsInLongDictations)
    }

    func testTurningItOffSurvivesARestart() throws {
        var config = Config.load()
        config.paragraphsInLongDictations = false
        try config.save()
        XCTAssertFalse(Config.load().paragraphsInLongDictations)
    }

    func testTheDefaultIsNeverWrittenToTheFile() throws {
        try Config.load().save()
        let saved = try String(contentsOf: Config.configURL, encoding: .utf8)
        XCTAssertFalse(saved.contains("paragraphsInLongDictations"))
        XCTAssertTrue(Config.load().paragraphsInLongDictations)
    }
}
