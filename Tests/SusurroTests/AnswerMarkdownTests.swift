import AppKit
import XCTest
@testable import Susurro

final class AnswerMarkdownTests: XCTestCase {
    func testLeadingLineBreaksAreTrimmedButAnIndentIsKept() {
        XCTAssertEqual(AnswerMarkdown.text(of: "\n\r\n\n  Hola\n"), "  Hola\n")
        XCTAssertEqual(AnswerMarkdown.attributed("\n\nHola").string, "Hola")
    }

    func testBoldIsSemiboldWithoutItsMarks() {
        let rendered = AnswerMarkdown.attributed("Es **muy** fácil")
        XCTAssertEqual(rendered.string, "Es muy fácil")
        XCTAssertEqual(font(of: rendered, at: 0), AnswerMarkdown.font)
        XCTAssertEqual(font(of: rendered, at: 3), AnswerMarkdown.boldFont)
        XCTAssertEqual(font(of: rendered, at: 7), AnswerMarkdown.font)
    }

    func testAnUnclosedBoldStaysBoldToTheEndOfItsLine() {
        let rendered = AnswerMarkdown.attributed("**Kapital\nmaß")
        XCTAssertEqual(rendered.string, "Kapital\nmaß")
        XCTAssertEqual(font(of: rendered, at: 6), AnswerMarkdown.boldFont)
        XCTAssertEqual(font(of: rendered, at: 8), AnswerMarkdown.font)
    }

    func testListItemsGetAMarkerAndAHangingIndent() {
        let rendered = AnswerMarkdown.attributed("- uno\n* dos\n• tres\n1. cuatro\n  - sub")
        XCTAssertEqual(rendered.string, "•\tuno\n•\tdos\n•\ttres\n1.\tcuatro\n•\tsub")
        let item = style(of: rendered, at: 0)
        XCTAssertEqual(item.firstLineHeadIndent, 0)
        XCTAssertEqual(item.headIndent, 18)
        XCTAssertEqual(item.tabStops.map(\.location), [18])
        let nested = style(of: rendered, at: rendered.length - 1)
        XCTAssertEqual(nested.firstLineHeadIndent, 18)
        XCTAssertEqual(nested.headIndent, 36)
        XCTAssertEqual(nested.tabStops.map(\.location), [36])
    }

    func testBlocksAreEightPointsApartItemsFourAndTheLinesOfAParagraphTouch() {
        let rendered = AnswerMarkdown.attributed("Uno\n\nDos\n- a\n- b\nTres\nCuatro\n\n\n- c")
        let starts = paragraphStarts(of: rendered)
        XCTAssertEqual(starts.count, 7)
        XCTAssertEqual(starts.map { style(of: rendered, at: $0).paragraphSpacingBefore }, [0, 8, 8, 4, 8, 0, 8])
    }

    func testEveryLineIsTwentyPointsTallInInkWithThePillsInkShadow() {
        let rendered = AnswerMarkdown.attributed("Uno\n- dos")
        for index in [0, rendered.length - 1] {
            let paragraph = style(of: rendered, at: index)
            XCTAssertEqual(paragraph.minimumLineHeight, 20)
            XCTAssertEqual(paragraph.maximumLineHeight, 20)
            XCTAssertEqual(rendered.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor, AnswerMarkdown.ink)
            XCTAssertEqual(rendered.attribute(.shadow, at: index, effectiveRange: nil) as? NSShadow, AnswerMarkdown.inkShadow)
        }
    }

    func testWhatHasStreamedInAlreadyRendersAsItWillOnceTheAnswerIsWhole() {
        let whole = "Hola **mundo**, ¿qué tal?\n\n- uno\n- **dos** y\n  - tres\n\nFin.\nOtra línea"
        let final = AnswerMarkdown.attributed(whole)
        for cut in whole.indices {
            let partial = AnswerMarkdown.attributed(String(whole[..<cut]))
            let lastBreak = (partial.string as NSString).range(of: "\n", options: .backwards)
            let range = NSRange(location: 0, length: lastBreak.location == NSNotFound ? 0 : NSMaxRange(lastBreak))
            XCTAssertTrue(partial.attributedSubstring(from: range).isEqual(to: final.attributedSubstring(from: range)),
                          "cut before \(whole.distance(from: whole.startIndex, to: cut))")
        }
    }

    func testThePlainCopyKeepsParagraphsAndBulletsAndDropsTheBoldMarks() {
        XCTAssertEqual(AnswerMarkdown.plainText("\nUno **dos**\n\n- a\n* b\n1. c\n  - d"), "Uno dos\n\n• a\n• b\n1. c\n  • d")
    }

    func testTheRichCopyIsTheBridgesHTMLOfTheShownText() {
        let answer = "\n**Hola**\n\n- uno"
        XCTAssertEqual(AnswerMarkdown.html(answer), RichTextBridge.markdownToHTML("**Hola**\n\n- uno"))
    }

    func testMeasuringLaysTheAnswerOutTwentyPointsALineInItsColumn() {
        let one = AnswerMarkdown.size(of: "Hola", width: 408)
        XCTAssertEqual(one.height, 20)
        XCTAssertLessThan(one.width, 60)
        XCTAssertEqual(AnswerMarkdown.size(of: "Uno\n\nDos", width: 408).height, 48)
        XCTAssertEqual(AnswerMarkdown.size(of: "- uno\n- dos", width: 408).height, 44)
        let long = AnswerMarkdown.size(of: String(repeating: "palabra ", count: 40), width: 408)
        XCTAssertLessThanOrEqual(long.width, 408)
        XCTAssertGreaterThan(long.height, 20)
        XCTAssertEqual(long.height.truncatingRemainder(dividingBy: 20), 0)
        XCTAssertEqual(AnswerMarkdown.size(of: "\n\n", width: 408), .zero)
    }

    private func font(of text: NSAttributedString, at index: Int) -> NSFont? {
        text.attribute(.font, at: index, effectiveRange: nil) as? NSFont
    }

    private func style(of text: NSAttributedString, at index: Int) -> NSParagraphStyle {
        text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle ?? .default
    }

    private func paragraphStarts(of text: NSAttributedString) -> [Int] {
        let string = text.string as NSString
        var starts: [Int] = []
        var location = 0
        while location < string.length {
            starts.append(location)
            location = NSMaxRange(string.paragraphRange(for: NSRange(location: location, length: 0)))
        }
        return starts
    }
}
