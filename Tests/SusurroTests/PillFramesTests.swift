#if DEBUG
import XCTest
@testable import Susurro

final class PillFramesScriptTests: XCTestCase {
    func testTheScriptWalksEveryTransitionOfTheDesign() {
        XCTAssertEqual(PillFrames.Script.cues.map(\.mark), [
            "01-appear-hold", "02-hold-hands-free", "03-hands-free-processing", "04-processing-error",
            "05-error-hide",
            "06-appear-hold", "07-hold-processing", "08-processing-hide",
            "09-appear-hold", "10-hold-cancel",
            "11-appear-hold", "12-hold-processing", "13-processing-hold",
            "14-hold-cancel", "15-appear-hold",
            "16-hold-cancel", "17-appear-hold", "18-hold-processing",
            "19-processing-error", "20-error-hold", "21-hold-hide",
            "22-appear-processing", "23-processing-answer", "24-answer-ask-again", "25-ask-again-think-again",
            "26-think-again-answer-again", "27-answer-again-long-answer", "28-long-answer-close-answer",
            "29-appear-processing", "30-processing-answer", "31-answer-close-answer",
        ])
    }

    func testEachChangeSettlesForAboutASecondExceptTheInterruptions() {
        let cues = PillFrames.Script.cues
        let pauses = Dictionary(uniqueKeysWithValues: zip(cues, cues.dropFirst()).map { ($0.mark, $1.at - $0.at) })
        let interruptions = ["12-hold-processing": 0.12, "14-hold-cancel": 0.14, "16-hold-cancel": 0.3,
                             "30-processing-answer": 0.2]
        let streams = ["23-processing-answer": 1.6, "26-think-again-answer-again": 1.6, "27-answer-again-long-answer": 2.6]
        for (mark, pause) in pauses where interruptions[mark] == nil && streams[mark] == nil {
            XCTAssert((0.9...1.2).contains(pause), "\(mark) settles for \(pause) s")
        }
        for (mark, pause) in interruptions.merging(streams, uniquingKeysWith: { $1 }) {
            XCTAssertEqual(pauses[mark] ?? 0, pause, accuracy: 1e-9, mark)
        }
    }

    func testTheBareBackdropShowsBeforeTheFirstChange() {
        XCTAssertGreaterThanOrEqual(PillFrames.Script.cues.first?.at ?? 0, 0.3)
    }

    func testTheLastChangeSettlesAndTheWholeRunStaysUnderThirtyFiveSeconds() {
        let last = PillFrames.Script.cues.last?.at ?? .infinity
        XCTAssertGreaterThanOrEqual(PillFrames.Script.duration, last + 0.9)
        XCTAssertLessThan(PillFrames.Script.duration, 35)
    }

    func testOnlyHoldingHandsFreeAndAFollowUpHearTheVoice() {
        let listening = PillFrames.Script.cues.filter(\.change.isListening).map(\.change)
        XCTAssertEqual(Set(listening.map { "\($0)" }), ["enter(Susurro.PillDemo.Stage.hold)", "enter(Susurro.PillDemo.Stage.handsFree)",
                                                         "enter(Susurro.PillDemo.Stage.askAgain)"])
        XCTAssertFalse(PillFrames.Change.enter(.cancel).isListening)
        XCTAssertFalse(PillFrames.Change.hide.isListening)
    }
}

final class PillFramesTimelineTests: XCTestCase {
    func testTheClockCountsMillisecondsSinceItsOriginInHostTicks() {
        let clock = PillFrames.Clock(origin: 5_000, nanosecondsPerTick: 125.0 / 3)
        XCTAssertEqual(clock.milliseconds(at: 5_000), 0)
        XCTAssertEqual(clock.milliseconds(at: 5_000 + 24_000_000), 1_000)
        XCTAssertEqual(clock.milliseconds(at: 5_000 + 400_000), 17)
    }

    func testAFrameIsNamedByItsMillisecondsSoTheNamesSortInTimeOrder() {
        XCTAssertEqual(PillFrames.FrameFile.name(at: 1_234), "001234.png")
        XCTAssertEqual(PillFrames.FrameFile.milliseconds(of: "001234.png"), 1_234)
        XCTAssertNil(PillFrames.FrameFile.milliseconds(of: "marks.csv"))
        XCTAssertLessThan(PillFrames.FrameFile.name(at: 999), PillFrames.FrameFile.name(at: 10_000))
    }

    func testATransitionShowsTheFrameBeforeItsMarkThenSevenHundredMillisecondsOfFrames() {
        let mark = PillFrames.Mark(name: "07-hold-processing", ms: 1_000)
        XCTAssertEqual(mark.frames(in: [900, 983, 1_000, 1_017, 1_700, 1_717]), [983, 1_000, 1_017, 1_700])
    }

    func testAFrameBelongsToTheMarkCurrentAtItsTime() {
        let marks = [PillFrames.Mark(name: "a", ms: 100), PillFrames.Mark(name: "b", ms: 500)]
        XCTAssertNil(PillFrames.Mark.current(at: 99, in: marks))
        XCTAssertEqual(PillFrames.Mark.current(at: 100, in: marks)?.name, "a")
        XCTAssertEqual(PillFrames.Mark.current(at: 499, in: marks)?.name, "a")
        XCTAssertEqual(PillFrames.Mark.current(at: 600, in: marks)?.name, "b")
    }

    func testMarksSurviveTheirCSV() {
        let marks = [PillFrames.Mark(name: "01-appear-hold", ms: 512), PillFrames.Mark(name: "02-hold-hands-free", ms: 1_515)]
        let csv = PillFrames.Mark.csv(marks)
        XCTAssertTrue(csv.hasPrefix("mark,ms\n01-appear-hold,512\n"))
        XCTAssertEqual(PillFrames.Mark.parse(csv: csv), marks)
    }

    func testTheCadenceIsTheMedianIntervalAndTheLongestGap() {
        let cadence = PillFrames.Cadence(frameTimes: [0, 17, 33, 50, 100])
        XCTAssertEqual(cadence?.median, 17)
        XCTAssertEqual(cadence?.longestGap, 50)
        XCTAssertNil(PillFrames.Cadence(frameTimes: [42]))
    }

    func testTheVideoHoldsEachFrameUntilTheNextOne() {
        XCTAssertEqual(PillFrames.videoTimeline(of: [100, 117, 200]), """
            ffconcat version 1.0
            file 'frames/000100.png'
            duration 0.017
            file 'frames/000117.png'
            duration 0.083
            file 'frames/000200.png'
            duration 0.017

            """)
    }

    func testTheCaptureRegionCountsFromTheTopLeftOfItsScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1_512, height: 982)
        let pill = CGRect(x: 596, y: 120, width: 320, height: 96)
        XCTAssertEqual(PillFrames.captureRegion(of: pill, on: screen), CGRect(x: 596, y: 766, width: 320, height: 96))
    }
}

final class PillFramesMetricTests: XCTestCase {
    func testTheBoxWrapsEveryPixelThatChangedBeyondTheNoise() {
        let backdrop = bitmap(width: 8, height: 6)
        let frame = backdrop.painting([(column: 2, row: 1), (column: 5, row: 4)], gray: 0)
        XCTAssertEqual(frame.boxOfChanges(since: backdrop), PillFrames.Box(minX: 1, maxX: 3, minY: 0.5, maxY: 2.5))
    }

    func testChangesWithinTheNoiseLeaveNoBox() {
        let backdrop = bitmap(width: 8, height: 6)
        let frame = backdrop.painting([(column: 3, row: 3)], gray: 250)
        XCTAssertNil(frame.boxOfChanges(since: backdrop))
    }

    func testTheStrengthIsTheLargestChangeOfAnyChannelAgainstTheBackdrop() {
        let backdrop = bitmap(width: 8, height: 6)
        let frame = backdrop.painting([(column: 2, row: 1)], gray: 200).painting([(column: 6, row: 4)], gray: 90)
        XCTAssertEqual(frame.strengthOfChanges(since: backdrop), 165)
        XCTAssertEqual(backdrop.strengthOfChanges(since: backdrop), 0)
    }

    func testABoxMeasuresItsSizeAndCenterInPoints() {
        let box = PillFrames.Box(minX: 104, maxX: 216, minY: 30, maxY: 66)
        XCTAssertEqual([box.width, box.height, box.centerX, box.centerY], [112, 36, 160, 48])
        XCTAssertEqual(PillFrames.Measurement(ms: 512, box: box, strength: 184).csvRow, "512,104.00,216.00,30.00,66.00,112.00,36.00,160.00,48.00,184")
        XCTAssertEqual(PillFrames.Measurement(ms: 512, box: nil, strength: 6).csvRow, "512,,,,,,,,,6")
    }

    func testAFrameKeepsItsPixelsAndRetinaScaleThroughItsPNG() throws {
        let blueGreenRedAlpha: [UInt8] = [10, 20, 30, 255, 40, 50, 60, 255, 70, 80, 90, 255, 0, 0, 0, 255]
        let image = try XCTUnwrap(PillFrames.image(fromBGRA: Data(blueGreenRedAlpha), width: 2, height: 2, bytesPerRow: 8))
        let file = FileManager.default.temporaryDirectory.appending(path: "pill-frame-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }

        try PillFrames.savePNG(image, to: file, scale: 2)
        let bitmap = try PillFrames.Bitmap(contentsOf: file)

        XCTAssertEqual(bitmap.scale, 2)
        XCTAssertEqual(Array(bitmap.rgba.prefix(8)), [30, 20, 10, 255, 60, 50, 40, 255])
    }

    private func bitmap(width: Int, height: Int) -> PillFrames.Bitmap {
        PillFrames.Bitmap(width: width, height: height, scale: 2, rgba: Array(repeating: 255, count: width * height * 4))
    }
}

final class PillFramesJumpTests: XCTestCase {
    func testASmoothSpringRaisesNothing() {
        let widths = (0...24).map { frame in 112 - 36 * settled(after: Double(frame) / 3) }
        XCTAssertEqual(PillFrames.findings(in: frames(widths: widths)), [])
    }

    func testAMorphThatSnapsIsFlaggedWhereTheNewShapeLands() {
        let findings = PillFrames.findings(in: frames(widths: [137, 137, 137, 66, 66, 66]))
        XCTAssertEqual(findings, [PillFrames.Finding(ms: 51, note: "jumps: width -71.0 pt, center x -35.5 pt")])
    }

    func testAPillThatGrowsForASingleFrameIsFlaggedGrowingAndShrinkingBack() {
        let findings = PillFrames.findings(in: frames(widths: [112, 112, 120, 112, 112]))
        XCTAssertEqual(findings, [
            PillFrames.Finding(ms: 34, note: "jumps: width +8.0 pt, center x +4.0 pt"),
            PillFrames.Finding(ms: 51, note: "jumps: width -8.0 pt, center x -4.0 pt"),
        ])
    }

    func testALongSpringThatAcceleratesAcrossAWideMorphRaisesNothing() {
        let stiffness = 2 * Double.pi / 0.4
        let widths = (0...30).map { frame in 52 + 137 * settled(after: stiffness * Double(frame) * 0.017) }
        XCTAssertEqual(PillFrames.findings(in: frames(widths: widths)), [])
    }

    func testEvenStepsShownAtJitteryMomentsRaiseNothing() {
        let measurements = [0, 25, 33, 67, 75, 100, 108, 133, 141].enumerated().map { index, ms in
            PillFrames.Measurement(ms: ms, box: PillFrames.Box(minX: 0, maxX: 100 - 4 * Double(index), minY: 0, maxY: 36))
        }
        XCTAssertEqual(PillFrames.findings(in: measurements), [])
    }

    func testAFadeThatThinsOutIntoTheBackdropRaisesNothing() {
        let strengths = [184, 150, 110, 80, 56, 38, 25, 16, 11, 9, 6, 4]
        XCTAssertEqual(PillFrames.findings(in: fading(through: strengths)), [])
    }

    func testAPillThatCutsOutWhileStillStrongIsFlagged() {
        let findings = PillFrames.findings(in: fading(through: [184, 150, 110, 80, 0, 0]))
        XCTAssertEqual(findings, [PillFrames.Finding(ms: 68, note: "the pill cuts out from strength 80")])
    }

    func testAJumpTellsHowStronglyThePillShowedOnItsFrame() {
        let measurements = [137.0, 137, 137, 66, 66, 66].enumerated().map { index, width in
            PillFrames.Measurement(ms: index * 17, box: PillFrames.Box(minX: 0, maxX: width, minY: 30, maxY: 66), strength: 82)
        }
        XCTAssertEqual(PillFrames.findings(in: measurements), [PillFrames.Finding(ms: 51, note: "jumps: width -71.0 pt, center x -35.5 pt at strength 82")])
    }

    func testASteadyMotionCapturedAtUnevenIntervalsRaisesNothing() {
        let measurements = [(0, 100.0), (17, 103.4), (50, 110.0), (67, 113.4), (100, 120.0)].map { ms, width in
            PillFrames.Measurement(ms: ms, box: PillFrames.Box(minX: 0, maxX: width, minY: 0, maxY: 36))
        }
        XCTAssertEqual(PillFrames.findings(in: measurements), [])
    }

    func testThePillVanishingForASingleFrameIsFlagged() {
        let measurements = frames(widths: [112, 112, 112]).enumerated().map { index, frame in
            index == 1 ? PillFrames.Measurement(ms: frame.ms, box: nil) : frame
        }
        XCTAssertEqual(PillFrames.findings(in: measurements), [PillFrames.Finding(ms: 17, note: "the pill vanishes for a single frame")])
    }

    func testThePillShowingForASingleFrameIsFlagged() {
        let measurements = [nil, PillFrames.Box(minX: 0, maxX: 10, minY: 0, maxY: 10), nil].enumerated().map {
            PillFrames.Measurement(ms: $0.offset * 17, box: $0.element)
        }
        XCTAssertEqual(PillFrames.findings(in: measurements), [PillFrames.Finding(ms: 17, note: "the pill shows for a single frame")])
    }

    private func settled(after phase: Double) -> Double {
        1 - (1 + phase) * exp(-phase)
    }

    private func fading(through strengths: [Int]) -> [PillFrames.Measurement] {
        strengths.enumerated().map { index, strength in
            let box = strength > PillFrames.noise ? PillFrames.Box(minX: 114, maxX: 206, minY: 32, maxY: 64) : nil
            return PillFrames.Measurement(ms: index * 17, box: box, strength: strength)
        }
    }

    private func frames(widths: [Double]) -> [PillFrames.Measurement] {
        widths.enumerated().map { index, width in
            PillFrames.Measurement(ms: index * 17, box: PillFrames.Box(minX: 0, maxX: width, minY: 30, maxY: 66))
        }
    }
}

private extension PillFrames.Bitmap {
    func painting(_ pixels: [(column: Int, row: Int)], gray: UInt8) -> PillFrames.Bitmap {
        var painted = rgba
        for pixel in pixels {
            let start = (pixel.row * width + pixel.column) * 4
            painted.replaceSubrange(start..<start + 3, with: [gray, gray, gray])
        }
        return PillFrames.Bitmap(width: width, height: height, scale: scale, rgba: painted)
    }
}
#endif
