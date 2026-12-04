import AppKit
import XCTest
@testable import Susurro

final class PillAnswerTests: XCTestCase {
    func testAQuestionStartsAnEmptyAnswerUnderItsInstruction() {
        let answer = PillAnswer()
        answer.ask("Tradúcelo al español")
        XCTAssertEqual(answer.instruction, "Tradúcelo al español")
        XCTAssertEqual(answer.text, "")
        XCTAssertEqual(answer.header, .asked)
        XCTAssertNil(answer.failure)
        XCTAssertFalse(answer.isComplete)
        XCTAssertFalse(answer.canCopy)
    }

    func testTheAnswerGrowsChunkByChunkWithoutItsLeadingLineBreaks() {
        let answer = PillAnswer()
        answer.ask("¿Qué significa?")
        answer.append("\n\nHo")
        answer.append("la")
        XCTAssertEqual(answer.text, "Hola")
        XCTAssertTrue(answer.canCopy)
        answer.complete()
        XCTAssertTrue(answer.isComplete)
    }

    func testAFollowUpQuietsTheAnswerWhileListeningAndThinkingThenReplacesIt() {
        let answer = PillAnswer()
        answer.ask("Tradúcelo")
        answer.append("Hola")
        answer.complete()
        answer.listen()
        XCTAssertEqual(answer.header, .listening)
        XCTAssertTrue(answer.isQuiet)
        XCTAssertEqual(answer.text, "Hola")
        answer.think()
        XCTAssertEqual(answer.header, .thinking)
        XCTAssertTrue(answer.isQuiet)
        answer.ask("¿Y en inglés?")
        XCTAssertEqual(answer.instruction, "¿Y en inglés?")
        XCTAssertEqual(answer.text, "")
        XCTAssertEqual(answer.header, .asked)
        XCTAssertFalse(answer.isQuiet)
        XCTAssertFalse(answer.isComplete)
    }

    func testACancelledFollowUpBringsTheAnswerBack() {
        let answer = PillAnswer()
        answer.ask("Explícamelo")
        answer.append("Hola")
        answer.listen()
        answer.stopListening()
        XCTAssertEqual(answer.header, .asked)
        XCTAssertEqual(answer.text, "Hola")
    }

    func testAFailureKeepsWhatHadArrivedAndEndsTheAnswer() {
        let answer = PillAnswer()
        answer.ask("Explícamelo")
        answer.append("Hola")
        answer.fail("Sin conexión con Groq")
        XCTAssertEqual(answer.text, "Hola")
        XCTAssertEqual(answer.failure, "Sin conexión con Groq")
        XCTAssertTrue(answer.isComplete)
        answer.ask("Otra vez")
        XCTAssertNil(answer.failure)
    }

    func testTheCopiedCheckmarkStaysUntilTheLatestCopyExpires() {
        let answer = PillAnswer()
        let first = answer.markCopied()
        let second = answer.markCopied()
        answer.clearCopied(first)
        XCTAssertTrue(answer.isCopied)
        answer.clearCopied(second)
        XCTAssertFalse(answer.isCopied)
    }

    func testCopyingEverythingWritesThePlainTextAndTheHTML() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("com.local.susurro.answer.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let answer = PillAnswer()
        answer.ask("Explícamelo")
        answer.append("\n**Dos** cambios:\n\n- uno\n- dos")
        answer.copyAll(to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "Dos cambios:\n\n• uno\n• dos")
        XCTAssertEqual(pasteboard.string(forType: .html), RichTextBridge.markdownToHTML("**Dos** cambios:\n\n- uno\n- dos"))
    }
}

@MainActor
final class AnswerTextViewTests: XCTestCase {
    func testCommandCCopiesTheSelectionOrEverythingWhenNothingIsSelected() {
        XCTAssertEqual(AnswerTextView.copying(NSRange(location: 2, length: 3), of: 10), .selection)
        XCTAssertEqual(AnswerTextView.copying(NSRange(location: 2, length: 0), of: 10), .everything)
        XCTAssertEqual(AnswerTextView.copying(NSRange(location: 0, length: 0), of: 0), .nothing)
    }

    func testTheCopyMenuItemStaysEnabledWithoutASelectionAndCopiesEverything() {
        let view = AnswerTextView.make()
        var copies = 0
        view.onCopyAll = { copies += 1 }
        let copy = NSMenuItem(title: "Copiar", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        XCTAssertFalse(view.validateUserInterfaceItem(copy))
        XCTAssertFalse(view.validateMenuItem(copy))
        view.string = "Hola"
        view.setSelectedRange(NSRange(location: 1, length: 0))
        XCTAssertTrue(view.validateUserInterfaceItem(copy))
        XCTAssertTrue(view.validateMenuItem(copy))
        view.copy(nil)
        XCTAssertEqual(copies, 1)
    }

    func testTheAnswerIsReadOnlySelectableTextOnTheGlass() {
        let view = AnswerTextView.make()
        XCTAssertFalse(view.isEditable)
        XCTAssertTrue(view.isSelectable)
        XCTAssertFalse(view.drawsBackground)
        XCTAssertNil(view.textLayoutManager)
        XCTAssertEqual(view.textContainer?.lineFragmentPadding, 0)
    }
}

final class AnswerScrollTests: XCTestCase {
    func testTheEdgesFadeOnlyWhereThereIsMoreToRead() {
        XCTAssertEqual(AnswerScroll.fades(offset: 0, visible: 300, content: 200), AnswerScroll.Fades(top: 0, bottom: 0))
        XCTAssertEqual(AnswerScroll.fades(offset: 0, visible: 300, content: 600), AnswerScroll.Fades(top: 0, bottom: 24))
        XCTAssertEqual(AnswerScroll.fades(offset: 0.5, visible: 300, content: 600), AnswerScroll.Fades(top: 0, bottom: 24))
        XCTAssertEqual(AnswerScroll.fades(offset: 100, visible: 300, content: 600), AnswerScroll.Fades(top: 16, bottom: 24))
        XCTAssertEqual(AnswerScroll.fades(offset: 299.5, visible: 300, content: 600), AnswerScroll.Fades(top: 16, bottom: 0))
    }

    func testTheReaderIsAtTheTailWhenNothingIsLeftBelow() {
        XCTAssertTrue(AnswerScroll.isAtTail(offset: 300, visible: 300, content: 600))
        XCTAssertTrue(AnswerScroll.isAtTail(offset: 299.5, visible: 300, content: 600))
        XCTAssertFalse(AnswerScroll.isAtTail(offset: 200, visible: 300, content: 600))
        XCTAssertTrue(AnswerScroll.isAtTail(offset: 0, visible: 300, content: 120))
    }
}
