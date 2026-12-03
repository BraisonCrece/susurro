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
        XCTAssertEqual(SelectionReader.validate(long, maxCharacters: nil), .selected(long))
        XCTAssertEqual(SelectionReader.validate(long, maxCharacters: 0), .selected(long))
        XCTAssertEqual(SelectionReader.validate(long, maxCharacters: -10), .selected(long))
    }

    func testSelectionValidationEnforcesConfiguredCharacterLimit() {
        XCTAssertEqual(SelectionReader.validate("12345", maxCharacters: 5), .selected("12345"))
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

        XCTAssertEqual(result, .selected("texto seleccionado"))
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
        XCTAssertEqual(result, .selected("copiado limpio"))
        XCTAssertEqual(pasteboard.string(forType: .string), "original clipboard")
    }

    // MARK: - Command prompt & output normalization

    func testCommandPromptWrapsSelectionAndInstructionAndIncludesVocabulary() {
        var config = Config.load()
        config.dictionary = ["Susurro", "Wispr Flow"]

        let system = PromptBuilder.commandSystemPrompt(config: config)
        let user = PromptBuilder.commandUserMessage(instruction: "tradúcelo al inglés",
                                                    selection: "Hola mundo")

        XCTAssertTrue(system.contains("<selected_text>"))
        XCTAssertTrue(system.contains("<instruction>"))
        XCTAssertTrue(system.contains("Susurro, Wispr Flow"))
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
