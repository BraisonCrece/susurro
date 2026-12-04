import XCTest
@testable import Susurro

final class SelectionReplyTests: XCTestCase {
    // MARK: - Where the selection lives

    func testOnlyATextFieldWhoseValueCanChangeIsEditable() {
        XCTAssertEqual(SelectionSite(role: "AXTextArea", subrole: nil, valueIsSettable: true), .editable)
        XCTAssertEqual(SelectionSite(role: "AXTextField", subrole: nil, valueIsSettable: true), .editable)
        XCTAssertEqual(SelectionSite(role: "AXComboBox", subrole: nil, valueIsSettable: true), .editable)
        XCTAssertEqual(SelectionSite(role: "AXTextField", subrole: "AXSearchField", valueIsSettable: true), .editable)
        XCTAssertEqual(SelectionSite(role: "AXGroup", subrole: nil, valueIsSettable: false), .readOnly)
        XCTAssertEqual(SelectionSite(role: "AXGroup", subrole: nil, valueIsSettable: true), .readOnly)
        XCTAssertEqual(SelectionSite(role: "AXTextArea", subrole: nil, valueIsSettable: false), .readOnly)
        XCTAssertEqual(SelectionSite(role: "AXStaticText", subrole: nil, valueIsSettable: false), .readOnly)
        XCTAssertEqual(SelectionSite(role: nil, subrole: nil, valueIsSettable: false), .readOnly)
    }

    func testASelectionReadWithoutKnowingWhereItLivesIsReadOnly() {
        XCTAssertEqual(CommandSelection(text: "Hola", format: .plainText).site, .readOnly)
        XCTAssertEqual(SelectionResult.selected(CommandSelection(text: "Hola", format: .html)).placed(at: .editable),
                       .selected(CommandSelection(text: "Hola", format: .html, site: .editable)))
        XCTAssertEqual(SelectionResult.none.placed(at: .editable), SelectionResult.none)
        XCTAssertEqual(SelectionResult.tooLong(limit: 5).placed(at: .editable), .tooLong(limit: 5))
    }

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

    // MARK: - Routing the reply

    func testAnAnswerOpensTheCardStreamsInAndFinishes() {
        var router = SelectionReply.Router()
        XCTAssertEqual(router.handle(.mode(.answer)), [.openCard])
        XCTAssertEqual(router.handle(.text("Ho")), [.appendToCard("Ho")])
        XCTAssertEqual(router.handle(.text("la")), [.appendToCard("la")])
        XCTAssertEqual(router.finish(), [.finishCard])
    }

    func testAReplacementIsPastedOnlyOnceWholeAndTrimmed() {
        var router = SelectionReply.Router()
        XCTAssertEqual(router.handle(.mode(.replace)), [])
        XCTAssertEqual(router.handle(.text("\nAlles klar, ")), [])
        XCTAssertEqual(router.handle(.text("ich schaue es mir an.\n")), [])
        XCTAssertEqual(router.finish(), [.paste("Alles klar, ich schaue es mir an.")])
    }

    func testAFailureNeverPastesAndFailsWhereTheUserIsLooking() {
        var replacing = SelectionReply.Router()
        _ = replacing.handle(.mode(.replace))
        _ = replacing.handle(.text("Alles klar"))
        XCTAssertEqual(replacing.fail("Sin conexión con el servidor"), [.fail("Sin conexión con el servidor")])
        let undecided = SelectionReply.Router()
        XCTAssertEqual(undecided.fail("Groq devolvió HTTP 500"), [.fail("Groq devolvió HTTP 500")])
        var answering = SelectionReply.Router()
        _ = answering.handle(.mode(.answer))
        XCTAssertEqual(answering.fail("Sin conexión con el servidor"), [.failCard("Sin conexión con el servidor")])
    }

    func testAReplacementOfOnlyBlanksIsAFailure() {
        var router = SelectionReply.Router()
        _ = router.handle(.mode(.replace))
        _ = router.handle(.text(" \n "))
        XCTAssertEqual(router.finish(), [.fail("el refinador devolvió una respuesta vacía")])
    }

    func testAFollowUpFailsInsideTheOpenCardEvenBeforeItsAnswerArrives() {
        let router = SelectionReply.Router(inOpenCard: true)
        XCTAssertEqual(router.fail("Sin conexión con el servidor"), [.failCard("Sin conexión con el servidor")])
    }

    // MARK: - Thread of follow-ups

    func testTheThreadKeepsTheSelectionAndEveryQuestionWithWhatItsAnswerSaid() {
        var thread = AnswerThread(selection: "Kannst du bitte bis Freitag prüfen?")
        thread.hear("ignorado")
        thread.ask("Tradúcelo al español")
        thread.hear("¿Puedes revisarlo ")
        thread.hear("antes del viernes?")
        thread.ask("¿Y en inglés?")
        XCTAssertEqual(thread.selection, "Kannst du bitte bis Freitag prüfen?")
        XCTAssertEqual(thread.turns, [AnswerThread.Turn(question: "Tradúcelo al español", answer: "¿Puedes revisarlo antes del viernes?"),
                                      AnswerThread.Turn(question: "¿Y en inglés?", answer: "")])
    }

    func testAFollowUpIsAlwaysAnsweredWhereverTheSelectionLives() {
        var thread = AnswerThread(selection: "Vale, lo reviso mañana.")
        XCTAssertEqual(DictationPipeline.site(asking: thread, about: .editable), .editable)
        thread.ask("Pásalo a alemán")
        XCTAssertEqual(DictationPipeline.site(asking: thread, about: .editable), .readOnly)
    }

    func testAFollowUpPromptOnlyAnswersAndReadsTheEarlierConversation() {
        var config = Config.load()
        config.dictionary = ["Susurro"]
        let followUp = PromptBuilder.selectionSystemPrompt(config: config, site: .readOnly, followingUp: true)
        XCTAssertTrue(followUp.contains("<conversation>"))
        XCTAssertTrue(followUp.contains("ANSWER"))
        XCTAssertFalse(followUp.contains("REPLACE"))
        XCTAssertTrue(followUp.hasSuffix("Susurro"))
        XCTAssertFalse(PromptBuilder.selectionSystemPrompt(config: config, site: .readOnly).contains("<conversation>"))
    }

    func testAFollowUpMessageCarriesTheSelectionTheConversationAndTheNewQuestion() {
        var thread = AnswerThread(selection: "Kannst du bitte prüfen?")
        thread.ask("Tradúcelo al español")
        thread.hear("¿Puedes revisarlo?")
        XCTAssertEqual(PromptBuilder.followUpUserMessage(thread, instruction: "¿Y en inglés?"), """
        <selected_text>
        Kannst du bitte prüfen?
        </selected_text>

        <conversation>
        <question>
        Tradúcelo al español
        </question>
        <answer>
        ¿Puedes revisarlo?
        </answer>
        </conversation>

        <instruction>
        ¿Y en inglés?
        </instruction>
        """)
    }

    // MARK: - Pipeline

    func testReplyStreamsTheModeThenTheText() async throws {
        let replies = pipeline().selectionReply(site: .editable) { _ in Self.chat(["REPLACE\nHo", "la"]) }
        let events = try await collect(replies)
        XCTAssertEqual(events, [.mode(.replace), .text("Hola")])
    }

    func testRateLimitBeforeTheFirstChunkFallsBackToTheOtherModel() async throws {
        let replies = pipeline().selectionReply(site: .editable) { model in
            model == Config.fallbackCleanupModel
                ? Self.chat(["ANSWER\nDe reserva"])
                : Self.chat([], failure: GroqClient.ClientError.http(.groq, 429, "TPD"))
        }
        let events = try await collect(replies)
        XCTAssertEqual(events, [.mode(.answer), .text("De reserva")])
    }

    func testFailureAfterTheFirstChunkIsNeverRetried() async {
        let replies = pipeline().selectionReply(site: .editable) { model in
            model == Config.fallbackCleanupModel
                ? Self.chat(["ANSWER\nOtra respuesta"])
                : Self.chat(["ANSWER\nHo"], failure: GroqClient.ClientError.http(.groq, 429, "TPD"))
        }
        var events: [SelectionReply.Event] = []
        do {
            for try await event in replies { events.append(event) }
            XCTFail("expected the rate limit to surface")
        } catch {
            XCTAssertEqual(error as? GroqClient.ClientError, .http(.groq, 429, "TPD"))
        }
        XCTAssertEqual(events, [.mode(.answer), .text("Ho")])
    }

    func testReplyWithoutTextFails() async {
        for chunks in [[], ["REPLACE\n"], ["ANSWER\n  \n"]] {
            let replies = pipeline().selectionReply(site: .editable) { _ in Self.chat(chunks) }
            do {
                _ = try await collect(replies)
                XCTFail("expected an empty reply to fail: \(chunks)")
            } catch {
                XCTAssertTrue(error is DictationPipeline.EmptyRefinement, "\(chunks): \(error)")
            }
        }
    }

    func testCancellingTheConsumerCancelsTheChat() async {
        let answered = expectation(description: "first text arrived")
        let cancelled = expectation(description: "chat cancelled")
        let replies = pipeline().selectionReply(site: .readOnly) { _ in
            AsyncThrowingStream { continuation in
                continuation.yield("ANSWER\nHola")
                continuation.onTermination = { termination in
                    if case .cancelled = termination { cancelled.fulfill() }
                }
            }
        }
        let consumer = Task {
            for try await event in replies where event == .text("Hola") { answered.fulfill() }
        }
        await fulfillment(of: [answered], timeout: 2)
        consumer.cancel()
        await fulfillment(of: [cancelled], timeout: 2)
    }

    // MARK: - Helpers

    /// Feeds the chunks, then merges consecutive text events.
    private func parse(_ chunks: [String], site: SelectionSite = .editable) -> [SelectionReply.Event] {
        var parser = SelectionReply.Parser(site: site)
        return merged(chunks.flatMap { parser.feed($0) } + parser.finish())
    }

    private func collect(_ replies: AsyncThrowingStream<SelectionReply.Event, Error>) async throws -> [SelectionReply.Event] {
        var events: [SelectionReply.Event] = []
        for try await event in replies { events.append(event) }
        return merged(events)
    }

    /// How text is split across events is not part of the contract; their order and the
    /// single leading mode are.
    private func merged(_ events: [SelectionReply.Event]) -> [SelectionReply.Event] {
        events.reduce(into: []) { merged, event in
            if case .text(let more) = event, case .text(let text)? = merged.last {
                merged[merged.count - 1] = .text(text + more)
            } else {
                merged.append(event)
            }
        }
    }

    private func pipeline() -> DictationPipeline {
        var config = Config.load()
        config.commandProvider = .groq
        config.commandModel = Config.defaultCleanupModel
        return DictationPipeline(config: config)
    }

    private static func chat(_ chunks: [String], failure: Error? = nil) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            chunks.forEach { continuation.yield($0) }
            continuation.finish(throwing: failure)
        }
    }
}
