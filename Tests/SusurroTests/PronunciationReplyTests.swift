import XCTest
@testable import Susurro

final class PronunciationReplyTests: XCTestCase {
    // MARK: - Marker

    func testTheMarkerNamesTheLanguageToSpeakAndOptionallyASlowPace() {
        XCTAssertEqual(Pronunciation.Marker(line: "PRONOUNCE de-DE"), .init(language: "de-DE", pace: .natural))
        XCTAssertEqual(Pronunciation.Marker(line: "PRONOUNCE en-GB SLOW"), .init(language: "en-GB", pace: .slow))
        XCTAssertEqual(Pronunciation.Marker(line: "  pronounce de-de slow "), .init(language: "de-DE", pace: .slow))
        XCTAssertEqual(Pronunciation.Marker(line: "[PRONOUNCE fr-FR]"), .init(language: "fr-FR", pace: .natural))
        XCTAssertEqual(Pronunciation.Marker(line: "PRONOUNCE: it"), .init(language: "it", pace: .natural))
        XCTAssertEqual(Pronunciation.Marker(line: "PRONOUNCE en_US"), .init(language: "en-US", pace: .natural))
    }

    func testAMarkerWithoutAKnownLanguageOrWithStrayWordsIsNoMarker() {
        XCTAssertNil(Pronunciation.Marker(line: "PRONOUNCE"))
        XCTAssertNil(Pronunciation.Marker(line: "PRONOUNCE xyz"))
        XCTAssertNil(Pronunciation.Marker(line: "PRONOUNCE de-DE FAST"))
        XCTAssertNil(Pronunciation.Marker(line: "PRONOUNCE de-DE SLOW please"))
        XCTAssertNil(Pronunciation.Marker(line: "PRONOUNCED de-DE"))
        XCTAssertNil(Pronunciation.Marker(line: "Pronounce it like this"))
    }

    func testAnUnfinishedLineCouldStillBecomeTheMarker() {
        for line in ["", "P", "PRON", "pronounce", "PRONOUNCE de-", "[PRONOUNCE de-DE"] {
            XCTAssertTrue(Pronunciation.Marker.couldStart(line), line)
        }
        for line in ["Pues", "Kapital", "PRONOUNCED"] {
            XCTAssertFalse(Pronunciation.Marker.couldStart(line), line)
        }
    }

    // MARK: - Body

    func testTheBodyIsTheTextToSpeakThenWhatItMeans() {
        let marker = Pronunciation.Marker(language: "de-DE", pace: .natural)
        XCTAssertEqual(Pronunciation(marker, body: "Kapitalmaßnahmen\noperaciones corporativas"),
                       Pronunciation(text: "Kapitalmaßnahmen", language: "de-DE", meaning: "operaciones corporativas"))
        XCTAssertEqual(Pronunciation(marker, body: "\n  das Eichhörnchen \n\n la ardilla\n"),
                       Pronunciation(text: "das Eichhörnchen", language: "de-DE", meaning: "la ardilla"))
        XCTAssertEqual(Pronunciation(marker, body: "Kapitalmaßnahmen"),
                       Pronunciation(text: "Kapitalmaßnahmen", language: "de-DE", meaning: ""))
    }

    func testQuotesAndEmphasisAroundTheTextOrTheMeaningAreDropped() {
        let marker = Pronunciation.Marker(language: "de-DE", pace: .slow)
        XCTAssertEqual(Pronunciation(marker, body: "«Kapitalmaßnahmen»\n*operaciones corporativas*"),
                       Pronunciation(text: "Kapitalmaßnahmen", language: "de-DE", meaning: "operaciones corporativas",
                                     pace: .slow))
        XCTAssertEqual(Pronunciation(marker, body: "**\"die Buchung\"**\n“el apunte”")?.text, "die Buchung")
    }

    func testAMeaningWrittenOverSeveralLinesReadsAsOne() {
        let marker = Pronunciation.Marker(language: "de-DE", pace: .natural)
        XCTAssertEqual(Pronunciation(marker, body: "Bis Freitag, bitte.\nPara el viernes,\npor favor.")?.meaning,
                       "Para el viernes, por favor.")
    }

    func testABodyWithNothingToSpeakIsNoPronunciation() {
        let marker = Pronunciation.Marker(language: "de-DE", pace: .natural)
        XCTAssertNil(Pronunciation(marker, body: ""))
        XCTAssertNil(Pronunciation(marker, body: "\n \n"))
        XCTAssertNil(Pronunciation(marker, body: "«»\nnada"))
    }

    func testAPronunciationReadsBackInTheMarkedFormItCameIn() {
        let pronunciation = Pronunciation(text: "die Kapitalmaßnahme", language: "de-DE",
                                          meaning: "la operación corporativa", pace: .slow)
        XCTAssertEqual(pronunciation.reply, "PRONOUNCE de-DE SLOW\ndie Kapitalmaßnahme\nla operación corporativa")
        XCTAssertEqual(Pronunciation(text: "Hallo", language: "de", meaning: "").reply, "PRONOUNCE de\nHallo")
    }

    // MARK: - Claude Code replies

    func testClaudeMarksAPronunciationWhereverTheSelectionLivesOrWithoutOne() {
        let reply = "PRONOUNCE de-DE\nKapitalmaßnahmen\noperaciones corporativas"
        let marker = Pronunciation.Marker(language: "de-DE", pace: .natural)
        for site: SelectionSite? in [.editable, .readOnly, nil] {
            var parser = CommandReply.Parser(site: site)
            let events = reply.unicodeScalars.map(String.init).flatMap { parser.feed($0) } + parser.finish()
            XCTAssertEqual(merged(events), [.mode(.pronounce(marker)), .text("Kapitalmaßnahmen\noperaciones corporativas")],
                           "\(String(describing: site))")
        }
    }

    func testClaudesPronunciationIsSpokenOnceItsReplyIsWhole() {
        var router = CommandReply.Router(catalog: DataCatalog(vault: Vault(), locale: Locale(identifier: "es")))
        XCTAssertEqual(router.handle(.mode(.pronounce(.init(language: "de-DE", pace: .slow)))), [])
        XCTAssertEqual(router.handle(.text("das Eichhörnchen\n")), [])
        XCTAssertEqual(router.handle(.text("la ardilla")), [])
        XCTAssertEqual(router.finish(), [.pronounce(Pronunciation(text: "das Eichhörnchen", language: "de-DE",
                                                                  meaning: "la ardilla", pace: .slow))])
    }

    func testClaudesPronunciationWithNothingToSpeakFailsWhereTheQuestionWasAsked() {
        let catalog = DataCatalog(vault: Vault(), locale: Locale(identifier: "es"))
        var fresh = CommandReply.Router(catalog: catalog)
        _ = fresh.handle(.mode(.pronounce(.init(language: "de-DE", pace: .natural))))
        XCTAssertEqual(fresh.finish(), [.refuse(Pronunciation.nothingToSpeak)])

        var followUp = CommandReply.Router(catalog: catalog, inOpenCard: true)
        _ = followUp.handle(.mode(.pronounce(.init(language: "de-DE", pace: .natural))))
        XCTAssertEqual(followUp.finish(), [.failCard(Pronunciation.nothingToSpeak)])
    }

    // MARK: - Groq and OpenRouter replies

    func testASelectionIsPronouncedEvenWhenItCannotBeChanged() {
        let marker = Pronunciation.Marker(language: "de-DE", pace: .natural)
        for site: SelectionSite in [.editable, .readOnly] {
            var parser = SelectionReply.Parser(site: site)
            let events = ["PRON", "OUNCE de", "-DE\nKapital", "maßnahmen\noperaciones corporativas"]
                .flatMap { parser.feed($0) } + parser.finish()
            XCTAssertEqual(merged(events), [.mode(.pronounce(marker)), .text("Kapitalmaßnahmen\noperaciones corporativas")],
                           "\(site)")
        }
    }

    func testAReadOnlySelectionIsStillNeverReplaced() {
        var parser = SelectionReply.Parser(site: .readOnly)
        XCTAssertEqual(merged(parser.feed("REPLACE\nHallo") + parser.finish()), [.mode(.answer), .text("Hallo")])
    }

    func testAnAnswerThatOnlyLooksLikeTheMarkerKeepsItsFirstLine() {
        var parser = SelectionReply.Parser(site: .readOnly)
        XCTAssertEqual(merged(parser.feed("PRONOUNCE it like «ka-pi-tal»\nand so on") + parser.finish()),
                       [.mode(.answer), .text("PRONOUNCE it like «ka-pi-tal»\nand so on")])
    }

    func testTheSelectionsPronunciationIsSpokenOnceItsReplyIsWhole() {
        var router = SelectionReply.Router()
        XCTAssertEqual(router.handle(.mode(.pronounce(.init(language: "en-US", pace: .natural)))), [])
        XCTAssertEqual(router.handle(.text("squirrel\nardilla")), [])
        XCTAssertEqual(router.finish(), [.pronounce(Pronunciation(text: "squirrel", language: "en-US", meaning: "ardilla"))])

        var empty = SelectionReply.Router(inOpenCard: true)
        _ = empty.handle(.mode(.pronounce(.init(language: "en-US", pace: .natural))))
        XCTAssertEqual(empty.finish(), [.failCard(Pronunciation.nothingToSpeak)])
    }

    // MARK: - Prompts

    func testEveryCommandPromptTeachesTheModelToPronounce() {
        let config = Config.load()
        let prompts = [
            PromptBuilder.claudeCommandSystemPrompt(config: config, hasSelection: true, site: .editable, hasSavedItems: false),
            PromptBuilder.claudeCommandSystemPrompt(config: config, hasSelection: true, site: .readOnly, hasSavedItems: false),
            PromptBuilder.claudeCommandSystemPrompt(config: config, hasSelection: false, site: nil, hasSavedItems: true),
            PromptBuilder.selectionSystemPrompt(config: config, site: .editable),
            PromptBuilder.selectionSystemPrompt(config: config, site: .readOnly),
            PromptBuilder.selectionSystemPrompt(config: config, site: .readOnly, followingUp: true),
        ]
        for prompt in prompts {
            XCTAssertTrue(prompt.contains("PRONOUNCE <language>"), prompt)
            XCTAssertTrue(prompt.contains("SLOW"), prompt)
            XCTAssertTrue(prompt.contains("BCP 47"), prompt)
        }
        XCTAssertTrue(PromptBuilder.claudeFollowUpUserMessage(instruction: "más despacio").contains("PRONOUNCE"))
    }

    // MARK: - Helpers

    private func merged<Event: Equatable>(_ events: [Event]) -> [Event] where Event: TextCarrying {
        events.reduce(into: []) { merged, event in
            if let more = event.carriedText, let text = merged.last?.carriedText {
                merged[merged.count - 1] = Event.carrying(text + more)
            } else {
                merged.append(event)
            }
        }
    }
}

private protocol TextCarrying {
    var carriedText: String? { get }
    static func carrying(_ text: String) -> Self
}

extension CommandReply.Event: TextCarrying {
    fileprivate var carriedText: String? {
        if case .text(let text) = self { text } else { nil }
    }

    fileprivate static func carrying(_ text: String) -> Self { .text(text) }
}

extension SelectionReply.Event: TextCarrying {
    fileprivate var carriedText: String? {
        if case .text(let text) = self { text } else { nil }
    }

    fileprivate static func carrying(_ text: String) -> Self { .text(text) }
}
