import XCTest
@testable import Susurro

final class SpeechSpanTests: XCTestCase {
    func testTrimsTheSilenceAroundTheWordsKeepingTheMargins() {
        let take = Take.silence(2) + Take.speech(1) + Take.silence(2)
        XCTAssertEqual(Take.span(of: take), .spoken(Take.samples(1.7)..<Take.samples(3.4)))
    }

    func testPausesBetweenWordsAreKept() {
        let take = Take.silence(1) + Take.speech(0.5) + Take.silence(2) + Take.speech(0.5) + Take.silence(1)
        XCTAssertEqual(Take.span(of: take), .spoken(Take.samples(0.7)..<Take.samples(4.4)))
    }

    func testSpeechNearTheEdgesIsClampedToTheTake() {
        let take = Take.silence(0.1) + Take.speech(1) + Take.silence(0.1)
        XCTAssertEqual(Take.span(of: take), .spoken(0..<take.count))
    }

    func testAnAllSpeechTakeIsKeptWhole() {
        let take = Take.speech(2)
        let span = Take.span(of: take)
        XCTAssertEqual(span, .spoken(0..<take.count))
        XCTAssertEqual(Array(span.trim(take)), take)
    }

    func testAShortWordStillCountsAsSpeech() {
        let take = Take.silence(1) + Take.speech(0.06) + Take.silence(1)
        XCTAssertEqual(Take.span(of: take), .spoken(Take.samples(0.7)..<Take.samples(1.46)))
    }

    func testATakeWithoutSpeechIsSilentAndKeptWhole() {
        let take = Take.silence(1) + Take.roomNoise(1)
        XCTAssertEqual(Take.span(of: take), .silent)
        XCTAssertEqual(Array(SpeechSpan.silent.trim(take)), take)
    }

    func testAnEmptyTakeIsSilent() {
        XCTAssertEqual(Take.span(of: []), .silent)
    }

    func testAClickShorterThanAFrameIsNotSpeech() {
        let take = Take.silence(1.015) + Take.click(0.01) + Take.silence(1)
        XCTAssertEqual(Take.span(of: take), .silent)
    }

    func testAClosingKeyClickDoesNotHoldBackTheTrim() {
        let take = Take.speech(1) + Take.silence(3) + Take.click(0.01) + Take.silence(0.2)
        XCTAssertEqual(Take.span(of: take), .spoken(0..<Take.samples(1.4)))
    }

    func testTrimKeepsOnlyTheSpokenSamples() {
        let take = Take.silence(1) + Take.speech(1) + Take.silence(1)
        let trimmed = Take.span(of: take).trim(take)
        XCTAssertEqual(trimmed.startIndex, Take.samples(0.7))
        XCTAssertEqual(trimmed.count, Take.samples(1.7))
    }
}

private enum Take {
    static let sampleRate = 16_000.0

    static func span(of take: [Int16]) -> SpeechSpan {
        SpeechSpan(in: take, sampleRate: sampleRate)
    }

    static func samples(_ seconds: Double) -> Int {
        Int((seconds * sampleRate).rounded())
    }

    static func silence(_ seconds: Double) -> [Int16] {
        Array(repeating: 0, count: samples(seconds))
    }

    static func speech(_ seconds: Double) -> [Int16] {
        tone(seconds, level: 0.1)
    }

    static func roomNoise(_ seconds: Double) -> [Int16] {
        tone(seconds, level: 0.005)
    }

    static func click(_ seconds: Double) -> [Int16] {
        Array(repeating: Int16.max / 2, count: samples(seconds))
    }

    private static func tone(_ seconds: Double, level: Double) -> [Int16] {
        (0..<samples(seconds)).map { index in
            let phase = 2 * Double.pi * 220 * Double(index) / sampleRate
            return Int16(sin(phase) * level * Double(Int16.max))
        }
    }
}
