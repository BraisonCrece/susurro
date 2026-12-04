#if DEBUG
import XCTest
@testable import Susurro

final class PillDemoTests: XCTestCase {
    @MainActor
    func testTheDemoCyclesEveryStateOverTheLightThenTheDarkThenTheColorfulBackdrop() {
        let stages = ["hold", "hands-free", "processing", "answer", "ask-again", "think-again", "answer-again",
                      "long-answer", "close-answer", "error", "cancel"]
        let cycle = PillDemo.script.map { "\($0.stage.rawValue)@\($0.backdrop.rawValue)" }
        XCTAssertEqual(cycle, ["light", "dark", "colorful"].flatMap { backdrop in stages.map { "\($0)@\(backdrop)" } })
    }

    func testTheCardScenesStreamTheirAnswersInWordsWellWithinTheirDwell() {
        for text in [PillDemo.Answers.translation, PillDemo.Answers.english, PillDemo.Answers.explanation] {
            let chunks = PillDemo.Answers.chunks(of: text)
            XCTAssertEqual(chunks.joined(), text)
            XCTAssertTrue(chunks.dropLast().allSatisfy { $0.last?.isWhitespace == true }, "\(chunks)")
            XCTAssertLessThan(Double(chunks.count) * PillDemo.Answers.pace, 2.4)
        }
    }

    func testACaptureRectCountsFromTheTopOfThePrimaryScreen() {
        let pill = CGRect(x: 640, y: 120, width: 320, height: 96)
        XCTAssertEqual(CaptureRect(frame: pill, primaryScreenHeight: 982).description, "640,766,320,96")
    }

    func testACaptureRectCoversAFractionalFrameWhole() {
        let pill = CGRect(x: 10.5, y: 20.25, width: 131, height: 40)
        XCTAssertEqual(CaptureRect(frame: pill, primaryScreenHeight: 982).description, "10,921,132,41")
    }

    func testSyntheticSpeechFillsAtLeastHalfThePillEverySecond() {
        for second in 0..<6 {
            let loudest = decibels(from: Double(second), to: Double(second + 1)).max() ?? -.infinity
            XCTAssertGreaterThan(loudest, -36, "second \(second)")
        }
    }

    func testSyntheticSpeechFallsSilentForAMomentBetweenPhrases() {
        let quietSamples = decibels(from: 0, to: 2.5).map { $0 < -52 }
        let longestQuietRun = quietSamples.reduce(into: (current: 0, longest: 0)) { run, isQuiet in
            run.current = isQuiet ? run.current + 1 : 0
            run.longest = max(run.longest, run.current)
        }.longest
        XCTAssertGreaterThanOrEqual(Double(longestQuietRun) * sampleInterval, 0.25)
    }

    func testSyntheticSpeechStaysWithinWhatAMicrophoneDelivers() {
        let samples = decibels(from: 0, to: 10)
        XCTAssertGreaterThan(samples.min() ?? -.infinity, -70)
        XCTAssertLessThanOrEqual(samples.max() ?? .infinity, -20 + 1e-6)
    }

    private let sampleInterval = 0.01

    private func decibels(from start: TimeInterval, to end: TimeInterval) -> [Double] {
        stride(from: start, to: end, by: sampleInterval).map { 20 * log10(Double(SyntheticSpeech.rms(at: $0))) }
    }
}
#endif
