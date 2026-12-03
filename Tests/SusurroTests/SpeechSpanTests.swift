import XCTest
@testable import Susurro

final class SpeechSpanTests: XCTestCase {
    func testTrimsTheSilenceAroundTheWordsKeepingTheMargins() {
        let take = Take.silence(2) + Take.speech(1) + Take.silence(2)
        XCTAssertEqual(Take.span(of: take), Take.spoken(from: 1.7, to: 3.4))
    }

    func testTrimKeepsOnlyTheSpokenSamples() {
        let take = Take.silence(1) + Take.speech(1) + Take.silence(1)
        XCTAssertEqual(Take.kept(from: take), Take.silence(0.3) + Take.speech(1) + Take.silence(0.4))
    }

    func testPausesBetweenWordsAreKept() {
        let take = Take.silence(1) + Take.speech(0.5) + Take.silence(2) + Take.speech(0.5) + Take.silence(1)
        XCTAssertEqual(Take.span(of: take), Take.spoken(from: 0.7, to: 4.4))
    }

    func testSpeechNearTheEdgesIsClampedToTheTake() {
        let take = Take.silence(0.1) + Take.speech(1) + Take.silence(0.1)
        XCTAssertEqual(Take.span(of: take), .spoken(0..<take.count))
    }

    func testAnAllSpeechTakeIsKeptWhole() {
        let take = Take.speech(2)
        XCTAssertEqual(Take.span(of: take), .spoken(0..<take.count))
        XCTAssertEqual(Take.kept(from: take), take)
    }

    func testATakeWithoutSpeechIsSilentAndKeptWhole() {
        let take = Take.silence(1) + Take.hum(1)
        XCTAssertEqual(Take.span(of: take), .silent)
        XCTAssertEqual(Take.kept(from: take), take)
    }

    func testAnEmptyTakeIsSilent() {
        XCTAssertEqual(Take.span(of: []), .silent)
    }

    func testSpeechStartingMidFrameKeepsAtLeastItsMargins() {
        let take = Take.silence(1.005) + Take.speech(1) + Take.silence(2)
        XCTAssertEqual(Take.span(of: take), Take.spoken(from: 0.7, to: 2.41))
    }

    func testSpeechMustRiseAboveTheSpeechThreshold() {
        let justUnder = Take.silence(1) + Take.steady(1, rms: 0.00599) + Take.silence(1)
        let justOver = Take.silence(1) + Take.steady(1, rms: 0.00601) + Take.silence(1)
        XCTAssertEqual(Take.span(of: justUnder), .silent)
        XCTAssertEqual(Take.span(of: justOver), Take.spoken(from: 0.7, to: 2.4))
    }

    func testAShortWordStillCountsAsSpeech() {
        let take = Take.silence(1) + Take.speech(0.06) + Take.silence(1)
        XCTAssertEqual(Take.span(of: take), Take.spoken(from: 0.7, to: 1.46))
    }

    func testSixtyMillisecondsOfSoundAlwaysCountAsSpeech() {
        for delay in Take.alignments {
            let take = Take.silence(1 + delay) + Take.speech(0.06) + Take.silence(1)
            XCTAssertNotEqual(Take.span(of: take), .silent, "starting \(delay) s late")
        }
    }

    func testFortyMillisecondsOfSoundAreNeverSpeech() {
        for delay in Take.alignments {
            let take = Take.silence(1 + delay) + Take.speech(0.04) + Take.silence(1)
            XCTAssertEqual(Take.span(of: take), .silent, "starting \(delay) s late")
        }
    }

    func testAKeyClickAloneIsNotSpeech() {
        for click in Take.keyClicks {
            let take = Take.silence(1 + click.delay) + Take.keyClick(click.duration) + Take.silence(1)
            XCTAssertEqual(Take.span(of: take), .silent, "\(click)")
        }
    }

    func testAClosingKeyClickDoesNotHoldBackTheTrim() {
        for click in Take.keyClicks {
            let take = Take.speech(1) + Take.silence(3 + click.delay) + Take.keyClick(click.duration) + Take.silence(0.2)
            XCTAssertEqual(Take.span(of: take), Take.spoken(from: 0, to: 1.4), "\(click)")
        }
    }

    func testASoftWordBeforeTheSpeechIsKept() {
        let take = Take.silence(1) + Take.softWord(0.8) + Take.silence(0.1) + Take.speech(1) + Take.silence(2)
        XCTAssertEqual(Take.span(of: take), Take.spoken(from: 0.7, to: 3.3))
    }

    func testASoftLastWordAfterTheSpeechIsKept() {
        let take = Take.silence(1) + Take.speech(1) + Take.silence(0.2) + Take.softWord(0.6) + Take.silence(2)
        XCTAssertEqual(Take.span(of: take), Take.spoken(from: 0.7, to: 3.2))
    }

    func testSoundNextToSpeechIsKeptDownToTheSoftSpeechFloor() {
        let justOver = Take.silence(1) + Take.speech(1) + Take.steady(0.5, rms: 0.00201) + Take.silence(2)
        let justUnder = Take.silence(1) + Take.speech(1) + Take.steady(0.5, rms: 0.00199) + Take.silence(2)
        XCTAssertEqual(Take.span(of: justOver), Take.spoken(from: 0.7, to: 2.9))
        XCTAssertEqual(Take.span(of: justUnder), Take.spoken(from: 0.7, to: 2.4))
    }

    func testSoftSoundBelongsToTheSpeechAcrossPausesOfUpToHalfASecond() {
        let afterAPause = Take.silence(1) + Take.speech(1) + Take.silence(0.5) + Take.softWord(0.3) + Take.silence(2)
        let afterASilence = Take.silence(1) + Take.speech(1) + Take.silence(0.6) + Take.softWord(0.3) + Take.silence(2)
        XCTAssertEqual(Take.span(of: afterAPause), Take.spoken(from: 0.7, to: 3.2))
        XCTAssertEqual(Take.span(of: afterASilence), Take.spoken(from: 0.7, to: 2.4))
    }

    func testASteadyHumDoesNotHoldBackTheTrim() {
        let take = Take.hum(1) + Take.speech(1) + Take.hum(3)
        XCTAssertEqual(Take.span(of: take), Take.spoken(from: 0.7, to: 2.4))
    }
}

private enum Take {
    static let sampleRate = 16_000.0
    static let alignments = Array(stride(from: 0.0, to: 0.02, by: 0.001))
    static let keyClicks = [0.02, 0.03, 0.04].flatMap { duration in
        alignments.map { delay in (duration: duration, delay: delay) }
    }

    static func span(of take: [Int16]) -> SpeechSpan {
        SpeechSpan(in: take, sampleRate: sampleRate)
    }

    static func kept(from take: [Int16]) -> [Int16] {
        Array(span(of: take).trim(take))
    }

    static func spoken(from start: TimeInterval, to end: TimeInterval) -> SpeechSpan {
        .spoken(samples(start)..<samples(end))
    }

    static func samples(_ seconds: Double) -> Int {
        Int((seconds * sampleRate).rounded())
    }

    static func silence(_ seconds: Double) -> [Int16] {
        Array(repeating: 0, count: samples(seconds))
    }

    static func speech(_ seconds: Double) -> [Int16] {
        tone(seconds, hertz: 220, rms: 0.07)
    }

    static func softWord(_ seconds: Double) -> [Int16] {
        tone(seconds, hertz: 220, rms: 0.0032)
    }

    static func hum(_ seconds: Double) -> [Int16] {
        tone(seconds, hertz: 100, rms: 0.0025)
    }

    static func steady(_ seconds: Double, rms: Double) -> [Int16] {
        let amplitude = Int16((rms * 32768).rounded())
        return (0..<samples(seconds)).map { $0.isMultiple(of: 2) ? amplitude : -amplitude }
    }

    static func keyClick(_ seconds: Double) -> [Int16] {
        (0..<samples(seconds)).map { index in
            let time = Double(index) / sampleRate
            let fading = 0.8 * exp(-5 * time / seconds)
            return Int16((sin(2 * .pi * 3000 * time) * fading * 32768).rounded())
        }
    }

    private static func tone(_ seconds: Double, hertz: Double, rms: Double) -> [Int16] {
        (0..<samples(seconds)).map { index in
            let phase = 2 * Double.pi * hertz * Double(index) / sampleRate
            return Int16((sin(phase) * rms * 2.squareRoot() * 32768).rounded())
        }
    }
}
