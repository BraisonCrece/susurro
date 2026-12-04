import XCTest
@testable import Susurro

final class PillLevelTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    func testTheFirstFrameShowsTheVoiceAtOnce() {
        let level = PillLevel()
        level.hear(rms(decibels: -30))
        XCTAssertEqual(level.loudness(at: start), 0.6875, accuracy: 1e-4)
    }

    func testAWhisperLeavesTheBarsLowAndAShoutFillsThem() {
        XCTAssertEqual(firstFrame(hearing: -60), 0)
        XCTAssertEqual(firstFrame(hearing: -52), 0, accuracy: 1e-4)
        XCTAssertEqual(firstFrame(hearing: -20), 1, accuracy: 1e-4)
        XCTAssertEqual(firstFrame(hearing: -6), 1)
    }

    func testEveryReaderOfTheSameFrameSharesOneSmoothingStep() {
        let level = PillLevel()
        level.hear(rms(decibels: -52))
        _ = level.loudness(at: start)
        level.hear(rms(decibels: -20))
        let first = level.loudness(at: start + 0.03)
        let second = level.loudness(at: start + 0.03)
        XCTAssertEqual(first, 1 - exp(-0.5), accuracy: 1e-4)
        XCTAssertEqual(second, first)
    }

    func testAFrameFromThePastNeverStepsTheLoudness() {
        let level = PillLevel()
        level.hear(rms(decibels: -52))
        _ = level.loudness(at: start)
        level.hear(rms(decibels: -20))
        let latest = level.loudness(at: start + 0.06)
        XCTAssertEqual(level.loudness(at: start + 0.03), latest)
        XCTAssertEqual(level.loudness(at: start + 0.06), latest)
    }

    private func firstFrame(hearing decibels: Float) -> CGFloat {
        let level = PillLevel()
        level.hear(rms(decibels: decibels))
        return level.loudness(at: start)
    }

    private func rms(decibels: Float) -> Float {
        pow(10, decibels / 20)
    }
}

final class PillRhythmTests: XCTestCase {
    private let moments = stride(from: 0.0, to: 3.2, by: 0.05).map { Date(timeIntervalSinceReferenceDate: 7_000 + $0) }

    func testTheFrozenRhythmHoldsTheRestingPose() {
        for moment in moments {
            XCTAssertEqual(PillRhythm.frozen.pulse(at: moment), 1)
            XCTAssertEqual((0..<5).map { PillRhythm.frozen.sway(ofBar: $0, at: moment) }, [0.6, 0.85, 1, 0.85, 0.6])
            XCTAssertEqual((0..<3).map { PillRhythm.frozen.lift(ofDot: $0, at: moment, since: moments[0]) }, [0, 0, 0])
        }
    }

    func testTheLiveRecordingDotPulsesFromThreeQuartersToFullEverySixteenTenthsOfASecond() {
        let pulse = moments.map(PillRhythm.live.pulse(at:))
        XCTAssertEqual(pulse.min() ?? 0, 0.75, accuracy: 0.01)
        XCTAssertEqual(pulse.max() ?? 0, 1, accuracy: 0.01)
        for moment in moments {
            XCTAssertEqual(PillRhythm.live.pulse(at: moment), PillRhythm.live.pulse(at: moment + 1.6), accuracy: 1e-9)
        }
    }

    func testTheLiveBarsSwayWithinTheirHeight() {
        let sways = moments.flatMap { moment in (0..<5).map { PillRhythm.live.sway(ofBar: $0, at: moment) } }
        XCTAssertGreaterThanOrEqual(sways.min() ?? 0, 0.5)
        XCTAssertLessThanOrEqual(sways.max() ?? 2, 1)
    }

    func testEachLiveDotRisesLikeTheDotBeforeItSixteenHundredthsOfASecondLater() {
        let start = moments[0]
        for moment in moments {
            for dot in 1..<3 {
                let lift = PillRhythm.live.lift(ofDot: dot, at: moment + 0.16, since: start)
                XCTAssertEqual(lift, PillRhythm.live.lift(ofDot: dot - 1, at: moment, since: start), accuracy: 1e-9)
                XCTAssertTrue((0...1).contains(lift))
            }
        }
    }

    func testTheWaveHoldsStillUntilItStartsAndThenRisesFromRest() {
        let start = moments[20]
        for moment in moments[..<20] {
            XCTAssertEqual((0..<3).map { PillRhythm.live.lift(ofDot: $0, at: moment, since: start) }, [0, 0, 0])
        }
        let firstSteps = (1...5).map { PillRhythm.live.lift(ofDot: 0, at: start + Double($0) * 0.01, since: start) }
        XCTAssertEqual(firstSteps, firstSteps.sorted())
        XCTAssertLessThan(firstSteps[0], 0.06)
        XCTAssertEqual(PillRhythm.live.lift(ofDot: 2, at: start + 0.3, since: start), 0)
    }
}

final class PillStateTests: XCTestCase {
    func testEveryStateSpeaksItsOwnLabelAndAnErrorSpeaksItsReason() {
        let labels = [PillState.holding, .handsFree, .processing, .failed("Sin conexión con Groq")].map(\.accessibilityLabel)
        XCTAssertEqual(labels, ["Grabando", "Grabando en manos libres", "Procesando", "Error: Sin conexión con Groq"])
    }
}

@MainActor
final class GlassPillPanelCardTests: XCTestCase {
    func testOnlyAShownCardTakesTheMouseAndMayBecomeKeyAndOnlyWhenItsTextNeedsIt() {
        let panel = GlassPillPanel()
        XCTAssertTrue(panel.becomesKeyOnlyIfNeeded)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(panel.canBecomeKey)
        panel.showsCard = true
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.canBecomeKey)
        panel.showsCard = false
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(panel.canBecomeKey)
    }

    func testEscapeAndCommandWCloseOnlyAShownCard() throws {
        let panel = GlassPillPanel()
        var closes = 0
        panel.onClose = { closes += 1 }
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
                                                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        panel.sendEvent(escape)
        panel.performClose(nil)
        XCTAssertEqual(closes, 0)
        panel.showsCard = true
        panel.sendEvent(escape)
        panel.performClose(nil)
        XCTAssertEqual(closes, 2)
    }
}

@MainActor
final class GlassPillPanelSwapTests: XCTestCase {
    func testRearrangedScreensMoveThePillOntoAFreshPanelCarryingTheSameContent() {
        let pill = GlassPill(rhythm: .frozen, motion: .reduced)
        let stranded = pill.panel
        let content = stranded.contentView
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        RunLoop.main.run(until: .now + 0.05)
        XCTAssertFalse(pill.panel === stranded)
        XCTAssertTrue(pill.panel.contentView === content)
        XCTAssertNil(stranded.contentView)
        XCTAssertFalse(stranded.isVisible)
    }
}
