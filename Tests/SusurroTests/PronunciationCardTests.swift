import AppKit
import XCTest
@testable import Susurro

final class PronunciationCardTests: XCTestCase {
    private let kapital = Pronunciation(text: "Kapitalmaßnahmen", language: "de-DE", meaning: "operaciones corporativas")

    // MARK: - Size

    func testThePronunciationCardHugsItsTextBetween320And440Points() {
        let widths: [CGFloat] = [0, 150, 288, 289, 400, 408]
        XCTAssertEqual(widths.map { card(measuring: CGSize(width: $0, height: 57)).width }, [320, 320, 320, 322, 432, 440])
    }

    func testThePronunciationCardIsItsTextAboveThePlayerUnderTheHeader() {
        XCTAssertEqual(card(measuring: CGSize(width: 200, height: 57)).height, 157)
        XCTAssertEqual(card(measuring: CGSize(width: 200, height: 110.4)).height, 211)
        XCTAssertEqual(card(measuring: CGSize(width: 200, height: 57), showingFailure: true).height, 185)
        XCTAssertEqual(card(measuring: CGSize(width: 200, height: 900)).height, 360)
    }

    func testTheTextIsMeasuredInTheWidestColumnThenInTheCardsOwn() {
        var asked: [CGFloat] = []
        let layout = PillLayout(scale: 2, measuringPronunciation: { _, width in
            asked.append(width)
            return CGSize(width: 150, height: 57)
        })
        _ = layout.pronunciationCardSize(kapital, showingFailure: false)
        XCTAssertEqual(asked, [408, 288])
    }

    // MARK: - Text

    func testAWordFitsOneLargeLineAboveItsLanguageAndMeaning() {
        let size = PronunciationText.size(of: kapital, width: PillLayout.answerTextWidth)
        XCTAssertEqual(size.height, 57)
        XCTAssertGreaterThan(size.width, PronunciationText.width(of: "Kapitalmaßnahmen", in: PronunciationText.wordFont) - 1)
        XCTAssertLessThan(size.width, 300)
        XCTAssertFalse(PronunciationText.isSentence(kapital, width: PillLayout.answerTextWidth))
    }

    func testAWordWithoutAMeaningStillShowsItsLanguage() {
        let bare = Pronunciation(text: "Hallo", language: "de", meaning: "")
        XCTAssertEqual(PronunciationText.size(of: bare, width: PillLayout.answerTextWidth).height, 57)
    }

    func testATextTooWideForOneLargeLineIsReadAsASentenceAndWraps() {
        let sentence = Pronunciation(
            text: "Kannst du bitte bis Freitag die Kapitalmaßnahmen für die Depots prüfen? Bei der Dividende von Allianz fehlt noch die Buchung.",
            language: "de-DE",
            meaning: "¿Puedes revisar antes del viernes las operaciones corporativas de las cuentas de valores? En el dividendo de Allianz aún falta el apunte.")
        XCTAssertTrue(PronunciationText.isSentence(sentence, width: PillLayout.answerTextWidth))
        let size = PronunciationText.size(of: sentence, width: PillLayout.answerTextWidth)
        XCTAssertEqual(size.width, PillLayout.answerTextWidth)
        XCTAssertEqual(size.height, 4 + 3 * 22 + 3 + 3 * 18)
    }

    func testAVeryLongTextIsCutToAFewLines() {
        let long = Pronunciation(text: String(repeating: "Kapitalmaßnahmen und Dividenden ", count: 40), language: "de-DE",
                                 meaning: String(repeating: "operaciones corporativas y dividendos ", count: 40))
        XCTAssertEqual(PronunciationText.size(of: long, width: PillLayout.answerTextWidth).height, 4 + 6 * 22 + 3 + 4 * 18)
    }

    func testTheLanguageIsNamedInSpanish() {
        XCTAssertEqual(PronunciationText.languageName(of: "de-DE"), "Alemán")
        XCTAssertEqual(PronunciationText.languageName(of: "en-GB"), "Inglés")
        XCTAssertEqual(PronunciationText.languageName(of: "fr"), "Francés")
    }

    // MARK: - What the card shows

    func testAPronunciationOpensWholeWaitingForItsVoice() {
        let answer = PillAnswer()
        answer.pronounce(kapital, asked: "¿Cómo se pronuncia?")

        XCTAssertEqual(answer.instruction, "¿Cómo se pronuncia?")
        XCTAssertEqual(answer.pronunciation, kapital)
        XCTAssertEqual(answer.voice, .arriving)
        XCTAssertEqual(answer.text, "Kapitalmaßnahmen")
        XCTAssertTrue(answer.isComplete)
        XCTAssertTrue(answer.canCopy)
        XCTAssertEqual(answer.generation, 1)
    }

    func testANewQuestionLeavesThePronunciationForItsAnswer() {
        let answer = PillAnswer()
        answer.pronounce(kapital, asked: "¿Cómo se pronuncia?")
        answer.ask("¿Qué significa?")
        answer.append("Operaciones corporativas.")

        XCTAssertNil(answer.pronunciation)
        XCTAssertEqual(answer.text, "Operaciones corporativas.")
        XCTAssertEqual(answer.generation, 2)
    }

    func testTheVoiceOfTheShownTextReachesTheCardWithItsPace() {
        let answer = PillAnswer()
        answer.pronounce(kapital, asked: "¿Cómo se pronuncia?")
        let ready = PillVoice.ready(peaks: [0.5, 1], duration: 1.8)

        XCTAssertTrue(answer.hear(ready, of: kapital.at(.slow)))
        XCTAssertEqual(answer.voice, ready)
        XCTAssertEqual(answer.pronunciation?.pace, .slow)
    }

    func testAVoiceForTextNoLongerShownIsIgnored() {
        let answer = PillAnswer()
        answer.pronounce(kapital, asked: "¿Cómo se pronuncia?")
        let singular = Pronunciation(text: "die Kapitalmaßnahme", language: "de-DE", meaning: "la operación corporativa")

        XCTAssertFalse(answer.hear(.failed("Sin conexión"), of: singular))
        XCTAssertEqual(answer.voice, .arriving)

        answer.ask("¿Qué significa?")
        XCTAssertFalse(answer.hear(.arriving, of: kapital))
    }

    func testThePlayingVoiceKnowsHowFarItHasGone() {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let playing = PillVoice.playing(peaks: [1], duration: 2, since: start)
        XCTAssertEqual(playing.progress(at: start.addingTimeInterval(0.5)), 0.25)
        XCTAssertEqual(playing.progress(at: start.addingTimeInterval(3)), 1)
        XCTAssertNil(PillVoice.ready(peaks: [1], duration: 2).progress(at: start))
    }

    func testCopyingAPronunciationCopiesItsText() {
        let answer = PillAnswer()
        answer.pronounce(kapital, asked: "¿Cómo se pronuncia?")
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("susurro-pronunciation-\(UUID())"))
        answer.copyAll(to: pasteboard)
        XCTAssertEqual(pasteboard.string(forType: .string), "Kapitalmaßnahmen")
    }

    // MARK: - Helpers

    private func card(measuring text: CGSize, showingFailure: Bool = false) -> CGSize {
        PillLayout(scale: 2, measuringPronunciation: { _, _ in text })
            .pronunciationCardSize(kapital, showingFailure: showingFailure)
    }
}
