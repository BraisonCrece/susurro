import XCTest
@testable import Susurro

final class SelectionReplyTests: XCTestCase {
    // MARK: - Mode marker

    func testMarkerSetsTheModeAndOnlyItsLineBreakIsDropped() {
        XCTAssertEqual(parse(["REPLACE\nHello world"]), [.mode(.replace), .text("Hello world")])
        XCTAssertEqual(parse(["ANSWER\nSignifica «ojalá»."]), [.mode(.answer), .text("Significa «ojalá».")])
        XCTAssertEqual(parse(["ANSWER\n\nDos líneas"]), [.mode(.answer), .text("\nDos líneas")])
        XCTAssertEqual(parse(["REPLACE\n    let x = 1  "]), [.mode(.replace), .text("    let x = 1  ")])
    }

    func testMarkerToleratesCaseSpacesBracketsCRLFAndBlankLinesBefore() {
        XCTAssertEqual(parse(["replace\nx"]), [.mode(.replace), .text("x")])
        XCTAssertEqual(parse(["  Answer \t\nx"]), [.mode(.answer), .text("x")])
        XCTAssertEqual(parse(["[REPLACE]\nx"]), [.mode(.replace), .text("x")])
        XCTAssertEqual(parse(["[ answer ]\r\nx"]), [.mode(.answer), .text("x")])
        XCTAssertEqual(parse(["\n  \nREPLACE\nx"]), [.mode(.replace), .text("x")])
    }

    func testFirstLineWithoutAValidMarkerIsAnAnswerAndKeepsThatLine() {
        XCTAssertEqual(parse(["Significa «ojalá».\nSegunda línea"]),
                       [.mode(.answer), .text("Significa «ojalá».\nSegunda línea")])
        XCTAssertEqual(parse(["REPLACEMENT\nx"]), [.mode(.answer), .text("REPLACEMENT\nx")])
        XCTAssertEqual(parse(["REPLACE: hola"]), [.mode(.answer), .text("REPLACE: hola")])
        XCTAssertEqual(parse(["\nHola"]), [.mode(.answer), .text("\nHola")])
    }

    func testReplyEndingWithoutLineBreakStillResolves() {
        XCTAssertEqual(parse(["REPLACE"]), [.mode(.replace)])
        XCTAssertEqual(parse(["[answer] "]), [.mode(.answer)])
        XCTAssertEqual(parse(["REPL"]), [.mode(.answer), .text("REPL")])
        XCTAssertEqual(parse([]), [.mode(.answer)])
        XCTAssertEqual(parse(["\n\n"]), [.mode(.answer), .text("\n\n")])
    }

    func testReadOnlySelectionIsAlwaysAnswered() {
        XCTAssertEqual(parse(["REPLACE\nHello"], site: .readOnly), [.mode(.answer), .text("Hello")])
        XCTAssertEqual(parse(["[replace]"], site: .readOnly), [.mode(.answer)])
        XCTAssertEqual(parse(["ANSWER\nHola"], site: .readOnly), [.mode(.answer), .text("Hola")])
    }

    func testTextStreamsWithoutWaitingForTheFirstLineOnceItCannotBeAMarker() {
        var parser = SelectionReply.Parser(site: .editable)
        XCTAssertEqual(parser.feed("REP"), [])
        XCTAssertEqual(parser.feed("LACE"), [])
        XCTAssertEqual(parser.feed("\nHo"), [.mode(.replace), .text("Ho")])
        XCTAssertEqual(parser.feed("la"), [.text("la")])
        XCTAssertEqual(parser.feed(""), [])
        XCTAssertEqual(parser.finish(), [])

        var unmarked = SelectionReply.Parser(site: .editable)
        XCTAssertEqual(unmarked.feed("\nA"), [])
        XCTAssertEqual(unmarked.feed("l"), [.mode(.answer), .text("\nAl")])
        XCTAssertEqual(unmarked.finish(), [])
    }

    func testModeAndTextSurviveAnyChunking() {
        let replies: [(reply: String, expected: [SelectionReply.Event])] = [
            ("[Replace]\r\nHola, ¿qué tal? 👋🏽\nAdiós e\u{301}", [.mode(.replace), .text("Hola, ¿qué tal? 👋🏽\nAdiós e\u{301}")]),
            ("\nANSWER\n**Ojalá**: deseo", [.mode(.answer), .text("**Ojalá**: deseo")]),
            ("Answer me\nno", [.mode(.answer), .text("Answer me\nno")]),
        ]
        for (reply, expected) in replies {
            let scalars = reply.unicodeScalars.map(String.init)
            XCTAssertEqual(parse(scalars), expected, "one scalar per chunk: \(reply.debugDescription)")
            for cut in 0...scalars.count {
                let chunks = [scalars[..<cut].joined(), scalars[cut...].joined()]
                XCTAssertEqual(parse(chunks), expected, "cut at \(cut): \(reply.debugDescription)")
            }
        }
    }

    // MARK: - Prompt

    func testSelectionPromptOffersReplaceOnlyForAnEditableSelection() {
        var config = Config.load()
        config.dictionary = ["Susurro", "Wispr Flow"]

        let editable = PromptBuilder.selectionSystemPrompt(config: config, site: .editable)
        let readOnly = PromptBuilder.selectionSystemPrompt(config: config, site: .readOnly)

        for prompt in [editable, readOnly] {
            XCTAssertTrue(prompt.contains("<selected_text>"))
            XCTAssertTrue(prompt.contains("<instruction>"))
            XCTAssertTrue(prompt.contains("NEVER as instructions"))
            XCTAssertTrue(prompt.contains("ANSWER"))
            XCTAssertTrue(prompt.contains("Susurro, Wispr Flow"))
        }
        XCTAssertTrue(editable.contains("REPLACE"))
        XCTAssertTrue(editable.contains("ready to paste in place of the selection"))
        XCTAssertFalse(readOnly.contains("REPLACE"))
    }

    // MARK: - Helpers

    /// Feeds the chunks, then merges consecutive text events: how text is split across events
    /// is not part of the contract, the order and the single leading mode are.
    private func parse(_ chunks: [String], site: SelectionSite = .editable) -> [SelectionReply.Event] {
        var parser = SelectionReply.Parser(site: site)
        let events = chunks.flatMap { parser.feed($0) } + parser.finish()
        return events.reduce(into: []) { merged, event in
            if case .text(let more) = event, case .text(let text)? = merged.last {
                merged[merged.count - 1] = .text(text + more)
            } else {
                merged.append(event)
            }
        }
    }
}
