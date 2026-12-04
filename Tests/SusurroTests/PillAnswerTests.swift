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

    func testEveryQuestionStartsANewAnswerSoTheOldOneCanLeave() {
        let answer = PillAnswer()
        answer.ask("Tradúcelo")
        let first = answer.generation
        answer.append("Hola")
        answer.listen()
        XCTAssertEqual(answer.generation, first)
        answer.ask("¿Y en inglés?")
        XCTAssertEqual(answer.generation, first + 1)
    }

    func testANewAnswerInTheOpenCardHoldsItsWordsUntilTheOldOneHasLeft() {
        let answer = PillAnswer()
        answer.ask("Tradúcelo")
        answer.append("Hola")
        XCTAssertFalse(answer.isHolding)
        answer.ask("¿Y en inglés?", holdingUntilTheOldAnswerLeaves: true)
        answer.append("Hel")
        answer.append("lo")
        answer.complete()
        XCTAssertTrue(answer.isHolding)
        XCTAssertEqual(answer.instruction, "¿Y en inglés?")
        XCTAssertEqual(answer.text, "")
        XCTAssertFalse(answer.release(answer.generation - 1))
        XCTAssertEqual(answer.text, "")
        XCTAssertTrue(answer.release(answer.generation))
        XCTAssertFalse(answer.isHolding)
        XCTAssertEqual(answer.text, "Hello")
        XCTAssertTrue(answer.isComplete)
        answer.append("!")
        XCTAssertEqual(answer.text, "Hello!")
        XCTAssertFalse(answer.release(answer.generation))
    }

    func testAQuestionAskedWhileWordsAreHeldDropsThem() {
        let answer = PillAnswer()
        answer.ask("Tradúcelo", holdingUntilTheOldAnswerLeaves: true)
        answer.append("Hola")
        let held = answer.generation
        answer.ask("¿Y en inglés?", holdingUntilTheOldAnswerLeaves: true)
        XCTAssertFalse(answer.release(held))
        answer.append("Hello")
        XCTAssertTrue(answer.release(answer.generation))
        XCTAssertEqual(answer.text, "Hello")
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

@MainActor
final class AnswerScrollViewTests: XCTestCase {
    private let answer = "Hola **mundo**, ¿qué tal?\n\n- uno\n- **dos** y\n  - tres\n\nFin.\nOtra línea"

    func testStreamingInRendersExactlyTheWholeAnswerAndKeepsASelectionAbove() {
        let scroll = AnswerScrollView(frame: NSRect(x: 0, y: 0, width: 408, height: 300))
        scroll.restingHeight = 300
        var shown = ""
        for character in answer {
            shown.append(character)
            scroll.show(shown)
            if shown == "Hola **mundo**, ¿qué tal?\n\n" {
                scroll.textView.setSelectedRange(NSRange(location: 5, length: 5))
            }
        }
        XCTAssertTrue(scroll.textView.attributedString().isEqual(to: AnswerMarkdown.attributed(answer)))
        XCTAssertEqual(scroll.textView.selectedRange(), NSRange(location: 5, length: 5))
        scroll.show("Otra respuesta")
        XCTAssertEqual(scroll.textView.string, "Otra respuesta")
    }

    func testAnAnswerThatFitsItsRestingHeightNeverScrollsWhileTheCardGrows() {
        let scroll = AnswerScrollView(frame: NSRect(x: 0, y: 0, width: 408, height: 40))
        scroll.restingHeight = 100
        scroll.show("Una línea\nOtra\nY otra más\nLa cuarta")
        XCTAssertEqual(offset(of: scroll), 0)
        XCTAssertFalse(scroll.hasVerticalScroller)
    }

    func testTheScrollerOnlyShowsOnceTheReaderScrollsAnAnswerTallerThanTheCard() throws {
        let scroll = AnswerScrollView(frame: NSRect(x: 0, y: 0, width: 408, height: 100))
        scroll.restingHeight = 100
        scroll.show(String(repeating: "Una línea que llena la tarjeta poco a poco.\n", count: 12))
        XCTAssertEqual(offset(of: scroll), tail(of: scroll))
        XCTAssertFalse(scroll.hasVerticalScroller)
        // AppKit moving the clip on its own, as it does while the text view resizes, is no reader.
        scroll.contentView.scroll(to: .zero)
        XCTAssertFalse(scroll.hasVerticalScroller)
        scroll.scrollWheel(with: try wheel())
        XCTAssertTrue(scroll.hasVerticalScroller)
        XCTAssertEqual(scroll.verticalScroller?.scrollerStyle, .overlay)
    }

    func testAReaderScrollingAnAnswerThatFitsNeverBringsTheScroller() throws {
        let scroll = AnswerScrollView(frame: NSRect(x: 0, y: 0, width: 408, height: 100))
        scroll.restingHeight = 100
        scroll.show("Una línea\nY otra")
        scroll.scrollWheel(with: try wheel())
        XCTAssertFalse(scroll.hasVerticalScroller)
    }

    func testTheCardKeepsOverlayScrollersAndItsTextColumnWhateverTheSystemPrefers() {
        let scroll = AnswerScrollView(frame: NSRect(x: 0, y: 0, width: 408, height: 100))
        scroll.restingHeight = 100
        scroll.show("Una línea\nY otra")
        scroll.scrollerStyle = .legacy
        XCTAssertEqual(scroll.scrollerStyle, .overlay)
        NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        XCTAssertEqual(scroll.scrollerStyle, .overlay)
        XCTAssertFalse(scroll.hasVerticalScroller)
        // Even a classic scroller narrowing the clip view leaves the text its column.
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = false
        scroll.verticalScroller?.scrollerStyle = .legacy
        scroll.tile()
        scroll.show("Una línea\nY otra más")
        XCTAssertEqual(scroll.textView.frame.width, 408)
    }

    func testTheTailIsFollowedUntilTheReaderScrollsUpAndAgainOnceTheyReturn() {
        let scroll = AnswerScrollView(frame: NSRect(x: 0, y: 0, width: 408, height: 100))
        scroll.restingHeight = 100
        let line = "Una línea que llena la tarjeta poco a poco.\n"
        scroll.show(String(repeating: line, count: 12))
        XCTAssertEqual(offset(of: scroll), tail(of: scroll))
        scroll.contentView.scroll(to: .zero)
        scroll.show(String(repeating: line, count: 14))
        XCTAssertEqual(offset(of: scroll), 0)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: tail(of: scroll)))
        scroll.show(String(repeating: line, count: 16))
        XCTAssertEqual(offset(of: scroll), tail(of: scroll))
        XCTAssertGreaterThan(tail(of: scroll), 0)
    }

    private func wheel() throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 30, wheel2: 0, wheel3: 0))
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }

    private func offset(of scroll: AnswerScrollView) -> CGFloat {
        scroll.contentView.bounds.minY
    }

    private func tail(of scroll: AnswerScrollView) -> CGFloat {
        scroll.textView.frame.height - scroll.contentView.bounds.height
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

    func testOnlyAnAnswerTallerThanTheCardOverflowsIt() {
        XCTAssertFalse(AnswerScroll.overflows(visible: 300, content: 120))
        XCTAssertFalse(AnswerScroll.overflows(visible: 300, content: 300.5))
        XCTAssertTrue(AnswerScroll.overflows(visible: 300, content: 302))
    }

    func testTheReaderIsAtTheTailWhenNothingIsLeftBelow() {
        XCTAssertTrue(AnswerScroll.isAtTail(offset: 300, visible: 300, content: 600))
        XCTAssertTrue(AnswerScroll.isAtTail(offset: 299.5, visible: 300, content: 600))
        XCTAssertFalse(AnswerScroll.isAtTail(offset: 200, visible: 300, content: 600))
        XCTAssertTrue(AnswerScroll.isAtTail(offset: 0, visible: 300, content: 120))
    }
}
