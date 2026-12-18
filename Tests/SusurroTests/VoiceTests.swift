import XCTest
@testable import Susurro

final class VoiceTests: XCTestCase {
    // MARK: - Reading the voice

    func testAClipSurvivesTheTripThroughWAV() throws {
        let clip = SpokenClip(samples: [0, 1200, -1200, 32767, -32768, 7], sampleRate: 24000)
        XCTAssertEqual(try SpokenClip(wav: clip.wav), clip)
    }

    func testGeminisWAVIsSixteenBitMonoPCM() throws {
        let wav = Self.wav(samples: [100, -100, 2000], sampleRate: 24000)
        let clip = try SpokenClip(wav: wav)
        XCTAssertEqual(clip.samples, [100, -100, 2000])
        XCTAssertEqual(clip.sampleRate, 24000)
        XCTAssertEqual(clip.duration, 3.0 / 24000, accuracy: 1e-9)
    }

    func testAStereoVoiceKeepsItsFirstChannel() throws {
        let wav = Self.wav(samples: [10, 99, 20, 99, 30, 99], sampleRate: 16000, channels: 2)
        XCTAssertEqual(try SpokenClip(wav: wav).samples, [10, 20, 30])
    }

    func testChunksBeforeTheAudioAndADataSizePastTheEndAreTolerated() throws {
        var wav = Self.wav(samples: [5, 6, 7, 8], sampleRate: 24000, extraChunk: true)
        wav.replaceSubrange(wav.count - 12..<wav.count - 8, with: [0xFF, 0xFF, 0xFF, 0xFF])
        XCTAssertEqual(try SpokenClip(wav: wav).samples, [5, 6, 7, 8])
    }

    func testAnythingButSixteenBitPCMIsUnreadable() {
        XCTAssertThrowsError(try SpokenClip(wav: Data("not audio".utf8))) { error in
            XCTAssertEqual(error as? VoiceError, .unreadable)
        }
        XCTAssertThrowsError(try SpokenClip(wav: Self.wav(samples: [1, 2], sampleRate: 24000, bitsPerSample: 8))) { error in
            XCTAssertEqual(error as? VoiceError, .unreadable)
        }
    }

    // MARK: - Silence and shape

    func testTheSilenceAroundTheVoiceIsTrimmedLeavingABreathEitherSide() throws {
        let rate = 1000
        let silence = [Int16](repeating: 0, count: 500)
        let voice = (0..<300).map { Int16($0.isMultiple(of: 2) ? 8000 : -8000) }
        let clip = SpokenClip(samples: silence + voice + silence, sampleRate: rate)

        let trimmed = try XCTUnwrap(clip.trimmingSilence())

        XCTAssertEqual(trimmed.samples.first(where: { $0 != 0 }), 8000)
        XCTAssertEqual(trimmed.samples.prefix { $0 == 0 }.count, 40)
        XCTAssertEqual(trimmed.samples.reversed().prefix { $0 == 0 }.count, 80)
        XCTAssertEqual(trimmed.duration, 0.42, accuracy: 0.001)
    }

    func testAClipWithNoVoiceHasNothingLeftOnceTrimmed() {
        XCTAssertNil(SpokenClip(samples: [Int16](repeating: 0, count: 2400), sampleRate: 24000).trimmingSilence())
        XCTAssertNil(SpokenClip(samples: [], sampleRate: 24000).trimmingSilence())
    }

    func testTheWaveformFollowsTheVoicesLoudnessWithAFloorForQuietBars() {
        let quiet = [Int16](repeating: 0, count: 100)
        let loud = (0..<100).map { Int16($0.isMultiple(of: 2) ? 10000 : -10000) }
        let soft = (0..<100).map { Int16($0.isMultiple(of: 2) ? 2500 : -2500) }
        let peaks = SpokenClip(samples: quiet + loud + soft + quiet, sampleRate: 1000).peaks(count: 4)

        XCTAssertEqual(peaks.count, 4)
        XCTAssertEqual(peaks[0], 0.08, accuracy: 1e-9)
        XCTAssertEqual(peaks[1], 1, accuracy: 1e-9)
        XCTAssertEqual(peaks[2], pow(0.25, 0.6), accuracy: 1e-6)
        XCTAssertEqual(peaks[3], 0.08, accuracy: 1e-9)
    }

    func testAClipShorterThanItsBarsStillDrawsEveryBar() {
        XCTAssertEqual(SpokenClip(samples: [3000, -3000], sampleRate: 1000).peaks(count: 44).count, 44)
        XCTAssertEqual(SpokenClip(samples: [], sampleRate: 1000).peaks(count: 3), [0.08, 0.08, 0.08])
    }

    // MARK: - What the voice is asked

    func testTheVoiceIsToldTheLanguageAndAccentToSpeakIn() {
        let word = Utterance(text: "Kapitalmaßnahmen", language: "de-DE", pace: .natural)
        XCTAssertEqual(word.instructions, "Pronounce this clearly in German (Germany), like a native speaker.")

        let british = Utterance(text: "schedule", language: "en-GB", pace: .natural)
        XCTAssertTrue(british.instructions.contains("English (United Kingdom)"))

        let bare = Utterance(text: "Hallo", language: "de", pace: .natural)
        XCTAssertTrue(bare.instructions.contains("in German,"))
    }

    func testASentenceIsReadAndASlowPaceGoesSyllableBySyllable() {
        let sentence = Utterance(text: "Kannst du bitte bis Freitag die Kapitalmaßnahmen prüfen?", language: "de-DE",
                                 pace: .natural)
        XCTAssertEqual(sentence.instructions, "Read this naturally and clearly in German (Germany), like a native speaker.")

        let slow = Utterance(text: "Kapitalmaßnahmen", language: "de-DE", pace: .slow)
        XCTAssertEqual(slow.instructions, """
            Say this slowly and clearly in German (Germany), syllable by syllable, like a patient language teacher. \
            Do not add any words.
            """)
    }

    func testAPronunciationIsHeardWithoutItsMeaning() {
        let pronunciation = Pronunciation(text: "das Eichhörnchen", language: "de-DE", meaning: "la ardilla", pace: .slow)
        XCTAssertEqual(pronunciation.utterance, Utterance(text: "das Eichhörnchen", language: "de-DE", pace: .slow))
    }

    func testTheSpeechRequestAsksOpenRouterForGeminisVoiceAsWAV() throws {
        var config = Config.load()
        config.openRouterApiKey = "sk-or-v1-secret"
        let request = try GroqClient(config: config).makeSpeechRequest(
            text: "Kapitalmaßnahmen", instructions: "Pronounce this clearly.", model: GeminiVoice.model, voice: GeminiVoice.speaker)

        XCTAssertEqual(request.url?.absoluteString, "https://openrouter.ai/api/v1/audio/speech")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-or-v1-secret")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Title"), "Susurro")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: String])
        XCTAssertEqual(json, [
            "model": "google/gemini-3.8-flash-tts", "input": "Kapitalmaßnahmen", "voice": "Kore",
            "response_format": "wav", "instructions": "Pronounce this clearly.",
        ])
    }

    func testWithoutAnOpenRouterKeyThereIsNoVoice() {
        var config = Config.load()
        config.openRouterApiKey = ""
        XCTAssertThrowsError(try GroqClient(config: config).makeSpeechRequest(
            text: "Hallo", instructions: "Say it.", model: GeminiVoice.model, voice: GeminiVoice.speaker)) { error in
            XCTAssertEqual(error as? GroqClient.ClientError, .missingApiKey(.openRouter))
        }
    }

    // MARK: - Helpers

    private static func wav(samples: [Int16], sampleRate: Int, channels: Int = 1, bitsPerSample: Int = 16,
                            extraChunk: Bool = false) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let audio = samples.reduce(into: Data()) { bytes, sample in
            withUnsafeBytes(of: sample.littleEndian) { bytes.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36 + audio.count + (extraChunk ? 12 : 0)))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(channels))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * channels * bitsPerSample / 8))
        append(UInt16(channels * bitsPerSample / 8)); append(UInt16(bitsPerSample))
        if extraChunk {
            data.append(contentsOf: Array("LIST".utf8)); append(UInt32(4)); data.append(contentsOf: Array("INFO".utf8))
        }
        data.append(contentsOf: Array("data".utf8)); append(UInt32(audio.count))
        data.append(audio)
        return data
    }
}
