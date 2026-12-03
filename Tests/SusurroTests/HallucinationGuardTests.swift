import XCTest
@testable import Susurro

final class HallucinationGuardTests: XCTestCase {
    func testDropsATrailingSignOff() {
        let screened = Whisper.screen(" Mañana te lo mando.", " Gracias por ver el vídeo.")
        XCTAssertEqual(screened.text, "Mañana te lo mando.")
        XCTAssertEqual(screened.droppedPhantomSegments, 1)
        XCTAssertEqual(screened.droppedSilentSegments, 0)
    }

    func testKeepsASignOffInTheMiddle() {
        let screened = Whisper.screen(" Me dijo:", " Gracias por ver el vídeo.", " Y colgó.")
        XCTAssertEqual(screened.text, "Me dijo: Gracias por ver el vídeo. Y colgó.")
        XCTAssertFalse(screened.droppedAnything)
    }

    func testKeepsASignOffInsideALongerEdgeSegment() {
        let screened = Whisper.screen(" Hola,", " y gracias por ver el vídeo que te mandé.")
        XCTAssertEqual(screened.text, "Hola, y gracias por ver el vídeo que te mandé.")
    }

    func testDropsStackedSignOffsAtTheEnd() {
        let screened = Whisper.screen(" Nos vemos el lunes.", " Gracias por ver el vídeo.",
                                      " Subtítulos realizados por la comunidad de Amara.org")
        XCTAssertEqual(screened.text, "Nos vemos el lunes.")
        XCTAssertEqual(screened.droppedPhantomSegments, 2)
    }

    func testDropsALeadingSignOff() {
        let screened = Whisper.screen(" Like and subscribe!", " Send the report today.")
        XCTAssertEqual(screened.text, "Send the report today.")
        XCTAssertEqual(screened.droppedPhantomSegments, 1)
    }

    func testRecognizesVideoSignOffsRegardlessOfCaseAndAccents() {
        for signOff in [" GRACIAS POR VER EL VIDEO", " Muchas gracias por ver el vídeo.", " Grazas por ver o vídeo.",
                        " Gràcies per veure el vídeo.", " Suscríbete al canal.", " ¡No olvides suscribirte!",
                        " Please subscribe.", " Like and subscribe!"] {
            XCTAssertEqual(Whisper.screen(" Hola.", signOff).text, "Hola.", signOff)
        }
    }

    func testKeepsClosingLinesPeopleReallyDictate() {
        for closing in [" Gracias por ver.", " Thanks for watching!", " Thank you for watching.",
                        " Merci d’avoir regardé !", " Obrigado por assistir.", " Vielen Dank fürs Zuschauen!",
                        " Grazie per la visione."] {
            let screened = Whisper.screen(" Te paso la grabación de la demo.", closing)
            XCTAssertEqual(screened.text, "Te paso la grabación de la demo.\(closing)", closing)
            XCTAssertFalse(screened.droppedAnything, closing)
        }
    }

    func testDropsAmaraSubtitleCreditsInEveryLanguageAtEitherEdge() {
        for credit in [" Subtítulos realizados por la comunidad de Amara.org",
                       " Subtitulado por la comunidad de Amara.org",
                       " Subtitles by the Amara.org community",
                       " Legendas pela comunidade Amara.org",
                       " Sous-titres réalisés par la communauté d’Amara.org",
                       " Untertitel der Amara.org-Community",
                       " Sottotitoli creati dalla comunità Amara.org",
                       " Subtítols realitzats per la comunitat d’Amara.org"] {
            XCTAssertEqual(Whisper.screen(" Revisa el contrato.", credit).text, "Revisa el contrato.", credit)
            XCTAssertEqual(Whisper.screen(credit, " Revisa el contrato.").text, "Revisa el contrato.", credit)
        }
    }

    func testDropsZDFSubtitleCreditsWhateverFollowsThem() {
        for credit in [" Untertitel im Auftrag des ZDF, 2017", " Untertitel im Auftrag des ZDF für funk, 2017",
                       " Untertitelung im Auftrag des ZDF, 2021"] {
            let screened = Whisper.screen(" Schick mir den Bericht.", credit)
            XCTAssertEqual(screened.text, "Schick mir den Bericht.", credit)
            XCTAssertEqual(screened.droppedPhantomSegments, 1, credit)
        }
    }

    func testKeepsRealSentencesThatOnlyResembleASubtitleCredit() {
        for sentence in ["Tamara organiza la cena del viernes.", "La Cámara organiza un congreso.",
                         "A câmara organizou a reunião.", "Amara organizó la reunión.",
                         "Subí los subtítulos a Amara.org ayer, revísalos.",
                         "Subtítulos listos, súbelos a Amara.org mañana."] {
            XCTAssertEqual(Whisper.screen(" \(sentence)").text, sentence, sentence)
            XCTAssertEqual(Whisper.screen(" Apunta esto.", " \(sentence)").text, "Apunta esto. \(sentence)", sentence)
        }
    }

    func testKeepsABareThanksAtTheEnd() {
        let screened = Whisper.screen(" Pásame el informe.", " Gracias.")
        XCTAssertEqual(screened.text, "Pásame el informe. Gracias.")
        XCTAssertFalse(screened.droppedAnything)
    }

    func testDropsASegmentOnlyWhenBothSilenceThresholdsAreCrossed() {
        let screened = Whisper.screen(
            Whisper.segment(" Uno.", noSpeech: 0.9, logProbability: -0.5),
            Whisper.segment(" Dos.", noSpeech: 0.3, logProbability: -1.5),
            Whisper.segment(" Tres.", noSpeech: 0.9, logProbability: -1.5),
            Whisper.segment(" Cuatro.", noSpeech: 0.6, logProbability: -1.0))
        XCTAssertEqual(screened.text, "Uno. Dos. Cuatro.")
        XCTAssertEqual(screened.droppedSilentSegments, 1)
    }

    func testMissingProbabilitiesNeverDropASegment() {
        let screened = Whisper.screen(
            Whisper.segment(" Uno.", noSpeech: nil, logProbability: -3),
            Whisper.segment(" Dos.", noSpeech: 0.99, logProbability: nil),
            Whisper.segment(" Tres.", noSpeech: nil, logProbability: nil))
        XCTAssertEqual(screened.text, "Uno. Dos. Tres.")
        XCTAssertFalse(screened.droppedAnything)
    }

    func testWhenNothingIsDroppedWhispersOwnTextIsKept() {
        let transcription = GroqClient.Transcription(
            text: " Hola, ¿qué tal?  Bien.\n", language: "Spanish",
            segments: [Whisper.segment(" Hola, qué tal?", noSpeech: 0.01, logProbability: -0.2),
                       Whisper.segment(" Bien.", noSpeech: 0.01, logProbability: -0.2)])
        let screened = HallucinationGuard.screen(transcription)
        XCTAssertEqual(screened.text, "Hola, ¿qué tal?  Bien.")
        XCTAssertFalse(screened.droppedAnything)
    }

    func testWithoutSegmentsThePlainTextIsKept() {
        let transcription = GroqClient.Transcription(text: "Gracias por ver el vídeo.", language: nil,
                                                     segments: [])
        let screened = HallucinationGuard.screen(transcription)
        XCTAssertEqual(screened.text, "Gracias por ver el vídeo.")
        XCTAssertFalse(screened.droppedAnything)
    }

    func testDroppingEverySegmentLeavesNothing() {
        let screened = Whisper.screen(
            Whisper.segment(" Gracias por ver el vídeo.", noSpeech: 0.1, logProbability: -0.2),
            Whisper.segment(" ...", noSpeech: 0.95, logProbability: -1.8))
        XCTAssertEqual(screened.text, "")
        XCTAssertEqual(screened.droppedSilentSegments, 1)
        XCTAssertEqual(screened.droppedPhantomSegments, 1)
    }
}

final class VerboseTranscriptionDecodingTests: XCTestCase {
    func testDecodesTheSegments() throws {
        let transcription = try GroqClient.Transcription(verboseJSON: Data("""
            {"task": "transcribe", "language": "Spanish", "duration": 2.4,
             "text": " Hola. Gracias por ver el vídeo.",
             "segments": [
               {"id": 0, "seek": 0, "start": 0, "end": 1.1, "text": " Hola.", "tokens": [1, 2],
                "temperature": 0, "avg_logprob": -0.21, "compression_ratio": 0.6, "no_speech_prob": 0.01},
               {"id": 1, "seek": 0, "start": 1.1, "end": 2.4, "text": " Gracias por ver el vídeo.",
                "tokens": [3], "temperature": 0, "avg_logprob": -1.3, "compression_ratio": 0.9,
                "no_speech_prob": 0.8}
             ]}
            """.utf8))
        XCTAssertEqual(transcription.text, " Hola. Gracias por ver el vídeo.")
        XCTAssertEqual(transcription.language, "Spanish")
        XCTAssertEqual(transcription.segments, [
            .init(text: " Hola.", noSpeechProbability: 0.01, averageLogProbability: -0.21),
            .init(text: " Gracias por ver el vídeo.", noSpeechProbability: 0.8, averageLogProbability: -1.3)
        ])
    }

    func testDecodesAResponseWithoutSegments() throws {
        let transcription = try GroqClient.Transcription(verboseJSON: Data("""
            {"text": " Hola.", "language": "Spanish"}
            """.utf8))
        XCTAssertEqual(transcription.text, " Hola.")
        XCTAssertEqual(transcription.segments, [])
    }

    func testMissingProbabilitiesDecodeAsUnknown() throws {
        let transcription = try GroqClient.Transcription(verboseJSON: Data("""
            {"text": " Hola.", "segments": [{"text": " Hola."}]}
            """.utf8))
        XCTAssertNil(transcription.language)
        XCTAssertEqual(transcription.segments,
                       [.init(text: " Hola.", noSpeechProbability: nil, averageLogProbability: nil)])
    }

    func testUnreadableSegmentsAreIgnoredInFavorOfThePlainText() throws {
        let transcription = try GroqClient.Transcription(verboseJSON: Data("""
            {"text": " Hola.", "segments": [{"id": 0, "no_speech_prob": 0.9}]}
            """.utf8))
        XCTAssertEqual(transcription.text, " Hola.")
        XCTAssertEqual(transcription.segments, [])
    }

    func testAResponseWithoutTextIsABadResponse() {
        XCTAssertThrowsError(try GroqClient.Transcription(verboseJSON: Data(#"{"segments": []}"#.utf8)))
    }
}

private enum Whisper {
    static func screen(_ texts: String...) -> ScreenedTranscript {
        screen(texts.map { segment($0, noSpeech: 0.01, logProbability: -0.2) })
    }

    static func screen(_ segments: GroqClient.Transcription.Segment...) -> ScreenedTranscript {
        screen(segments)
    }

    static func segment(_ text: String, noSpeech: Double?,
                        logProbability: Double?) -> GroqClient.Transcription.Segment {
        .init(text: text, noSpeechProbability: noSpeech, averageLogProbability: logProbability)
    }

    private static func screen(_ segments: [GroqClient.Transcription.Segment]) -> ScreenedTranscript {
        let text = segments.map(\.text).joined()
        return HallucinationGuard.screen(GroqClient.Transcription(text: text, language: "Spanish",
                                                                 segments: segments))
    }
}
