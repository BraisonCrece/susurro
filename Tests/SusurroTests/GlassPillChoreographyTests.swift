import SwiftUI
import XCTest
@testable import Susurro

final class PillChoreographyTests: XCTestCase {
    private let full = PillChoreography(reducesMotion: false)
    private let reduced = PillChoreography(reducesMotion: true)
    private let failure = PillState.failed("Sin conexión con Groq")

    func testAListeningPillBudsFromItsDropThenSpreadsThenLightsItsInk() {
        let beats = full.show(.holding, over: nil)
        XCTAssertEqual(beats.map(\.scene), [scene(.holding, .budding), scene(.holding, .forming), scene(.holding)])
        XCTAssertEqual(beats.first?.delay, 0)
        XCTAssertTrue(beats.map(\.delay).isStrictlyIncreasing)
        XCTAssertLessThanOrEqual(beats.last?.delay ?? .infinity, 0.3)
    }

    func testProcessingOrAnErrorAppearsWholeWithoutBudding() {
        for state in [PillState.processing, failure] {
            let beats = full.show(state, over: nil)
            XCTAssertEqual(beats.map(\.scene), [scene(state, .forming), scene(state)])
            XCTAssertTrue(beats.map(\.delay).isStrictlyIncreasing)
        }
    }

    func testAChangeOnAShownPillMorphsInOneBeatOnASpringThatNeverOvershoots() {
        for (from, to) in [(PillState.holding, PillState.processing), (.processing, .holding), (.holding, .handsFree)] {
            let beats = full.show(to, over: scene(from))
            XCTAssertEqual(beats.map(\.scene), [scene(to)], "\(from) to \(to)")
            XCTAssertEqual(beats.first?.delay, 0)
            guard let curve = beats.first?.curve else { continue }
            XCTAssertEqual(curve.animation, .spring(duration: curve.duration, bounce: 0), "\(from) to \(to)")
        }
    }

    func testLeavingAnErrorClearsItsWordsBeforeTheGlassReshapes() {
        for notice in [failure, PillState.confirmed("#42 → Hecha")] {
            for to in [PillState.holding, .handsFree, .processing] {
                let beats = full.show(to, over: scene(notice))
                XCTAssertEqual(beats.map(\.scene), [scene(notice, .leaving), scene(to, .forming), scene(to)], "\(notice) -> \(to)")
                XCTAssertTrue(beats.map(\.delay).isStrictlyIncreasing, "\(notice) -> \(to)")
            }
        }
    }

    func testAnErrorClearsTheOldInkThenWidensItsCapsuleAndLightsItsWordsAsTheGlassIsNearlyFormed() {
        for from in [PillState.processing, .holding] {
            let beats = full.show(failure, over: scene(from))
            XCTAssertEqual(beats.map(\.scene), [scene(from, .leaving), scene(failure, .forming), scene(failure)], "\(from)")
            guard beats.count == 3 else { continue }
            XCTAssertEqual(beats[0].delay, 0)
            XCTAssertLessThan(beats[0].curve.duration, beats[1].curve.duration)
            XCTAssertEqual(beats[1].curve.animation, .spring(duration: beats[1].curve.duration, bounce: 0))
            XCTAssertTrue(beats.map(\.delay).isStrictlyIncreasing)
            XCTAssertLessThan(beats[2].delay - beats[1].delay, beats[1].curve.duration)
        }
    }

    func testAChangeDuringTheAppearFinishesTheAppearInTheNewState() {
        XCTAssertEqual(full.show(.handsFree, over: scene(.holding, .budding)).map(\.scene), [scene(.handsFree, .forming), scene(.handsFree)])
        XCTAssertEqual(full.show(.handsFree, over: scene(.holding, .forming)).map(\.scene), [scene(.handsFree)])
    }

    func testAnErrorDuringTheAppearClearsTheInkBeforeTheGlassWidensToItsWords() {
        XCTAssertEqual(full.show(failure, over: scene(.processing, .forming)).map(\.scene),
                       [scene(.processing, .leaving), scene(failure, .forming), scene(failure)])
        XCTAssertEqual(full.show(.holding, over: scene(failure, .forming)).map(\.scene),
                       [scene(failure, .leaving), scene(.holding, .forming), scene(.holding)])
    }

    func testAShowDuringAHideLightsTheInkAgainOnTheGlassThatIsStillThere() {
        XCTAssertEqual(full.show(.holding, over: scene(.holding, .leaving)).map(\.scene), [scene(.holding)])
    }

    func testHidingTakesTheInkOffBeforeTheGlassDissolves() {
        for state in [PillState.holding, .processing, failure] {
            let beats = full.hide(scene(state))
            XCTAssertEqual(beats.map(\.scene), [scene(state, .leaving), nil])
            XCTAssertEqual(beats.first?.delay, 0)
            XCTAssertGreaterThan(beats.last?.delay ?? 0, 0)
        }
    }

    func testTheGlassDissolvesOnACurveThatEndsWhenItsDurationEndsSoAnAppearNeverWaitsOnATail() {
        for beats in [full.hide(scene(.processing)), full.cancel(scene(.holding)), full.hide(scene(.holding, .budding))] {
            guard let dissolve = beats.last else { return XCTFail("no dissolve") }
            XCTAssertNil(dissolve.scene)
            XCTAssertEqual(dissolve.curve, .easeOut(dissolve.curve.duration))
        }
    }

    func testABuddingPillDissolvesAtOnce() {
        XCTAssertEqual(full.hide(scene(.holding, .budding)).map(\.scene), [nil])
        XCTAssertEqual(full.cancel(scene(.holding, .budding)).map(\.scene), [nil])
    }

    func testCancellingFlattensTheBarsThenLeavesFasterThanAHide() {
        let flat = PillScene(state: .holding, isFlattened: true)
        let gone = PillScene(state: .holding, stage: .leaving, isFlattened: true)
        let cancel = full.cancel(scene(.holding))
        let hide = full.hide(scene(.holding))
        XCTAssertEqual(cancel.map(\.scene), [flat, gone, nil])
        guard cancel.count == 3, hide.count == 2 else { return }
        XCTAssertEqual(cancel.first?.curve, .easeOut(0.12))
        XCTAssertEqual(cancel[1].delay, 0.12, accuracy: 1e-9)
        XCTAssertLessThan(cancel[2].delay - cancel[1].delay, hide[1].delay)
        XCTAssertLessThan(cancel[2].curve.duration, hide[1].curve.duration)
    }

    func testNothingHidesOrCancelsWhenThePillIsAlreadyHidden() {
        XCTAssertEqual(full.hide(nil), [])
        XCTAssertEqual(full.cancel(nil), [])
        XCTAssertEqual(reduced.hide(nil), [])
    }

    func testReducedMotionCrossfadesEveryChangeInOneQuickBeat() {
        let crossfade = PillCurve.easeInOut(0.15)
        XCTAssertEqual(reduced.show(.holding, over: nil), [PillBeat(scene: scene(.holding), curve: crossfade)])
        XCTAssertEqual(reduced.show(.processing, over: scene(.holding)), [PillBeat(scene: scene(.processing), curve: crossfade)])
        XCTAssertEqual(reduced.show(.handsFree, over: scene(.holding, .budding)), [PillBeat(scene: scene(.handsFree), curve: crossfade)])
        XCTAssertEqual(reduced.hide(scene(.processing)), [PillBeat(scene: nil, curve: crossfade)])
        XCTAssertEqual(reduced.cancel(scene(.holding)), [PillBeat(scene: nil, curve: crossfade)])
    }

    private func scene(_ state: PillState, _ stage: PillScene.Stage = .shown) -> PillScene {
        PillScene(state: state, stage: stage)
    }
}

final class PillCardChoreographyTests: XCTestCase {
    private let full = PillChoreography(reducesMotion: false)
    private let reduced = PillChoreography(reducesMotion: true)
    private let card = PillState.answering(CGSize(width: 300, height: 140))
    private let taller = PillState.answering(CGSize(width: 440, height: 220))

    func testTheCardOpensOutOfTheProcessingPillOnTheMockupsBeats() {
        let beats = full.show(card, over: scene(.processing))
        XCTAssertEqual(beats.map(\.scene), [scene(.processing, .leaving), scene(card, .forming), scene(card)])
        XCTAssertEqual(beats.map(\.delay), [0, 0.08, 0.28])
        XCTAssertEqual(beats.map(\.curve), [.spring(0.15), .spring(0.42), .spring(0.25)])
    }

    func testTheCardOpensOutOfAnyShownPillOnceItsInksHaveLeft() {
        for from in [PillState.holding, .handsFree, .failed("Sin conexión")] {
            XCTAssertEqual(full.show(card, over: scene(from)).map(\.scene), [scene(from, .leaving), scene(card, .forming), scene(card)], "\(from)")
        }
    }

    func testACardOnAHiddenPillMaterializesThenShowsItsWords() {
        let beats = full.show(card, over: nil)
        XCTAssertEqual(beats.map(\.scene), [scene(card, .forming), scene(card)])
        XCTAssertEqual(beats.first?.delay, 0)
    }

    func testANewSizeGrowsTheCardOnASpringKeepingWhatItShows() {
        XCTAssertEqual(full.show(taller, over: scene(card)), [PillBeat(scene: scene(taller), curve: .spring(0.35))])
        XCTAssertEqual(full.resize(scene(card, .forming), to: taller), PillBeat(scene: scene(taller, .forming), curve: .spring(0.35)))
        XCTAssertEqual(full.resize(scene(card, .leaving), to: taller), PillBeat(scene: scene(taller), curve: .spring(0.35)))
    }

    func testClosingTakesTheWordsOffThenShrinksTheCardIntoTheProcessingPillThenDissolvesIt() {
        let beats = full.hide(scene(card))
        XCTAssertEqual(beats.map(\.scene), [scene(card, .leaving), scene(.processing, .leaving), nil])
        XCTAssertEqual(beats.map(\.delay), [0, 0.06, 0.2])
        XCTAssertEqual(beats.map(\.curve), [.spring(0.15), .spring(0.3), .easeOut(0.22)])
        XCTAssertEqual(full.cancel(scene(card)), beats)
    }

    func testLeavingTheCardForAnotherStateClearsItsWordsBeforeTheGlassReshapes() {
        for to in [PillState.holding, .processing] {
            XCTAssertEqual(full.show(to, over: scene(card)).map(\.scene), [scene(card, .leaving), scene(to, .forming), scene(to)], "\(to)")
        }
    }

    func testReducedMotionFadesTheCardInAndOutAndJumpsToEveryNewSize() {
        let crossfade = PillCurve.easeInOut(0.15)
        XCTAssertEqual(reduced.show(card, over: scene(.processing)), [PillBeat(scene: scene(card), curve: crossfade)])
        XCTAssertEqual(reduced.show(taller, over: scene(card)), [PillBeat(scene: scene(taller), curve: .easeOut(0))])
        XCTAssertEqual(reduced.hide(scene(card)), [PillBeat(scene: nil, curve: crossfade)])
    }

    private func scene(_ state: PillState, _ stage: PillScene.Stage = .shown) -> PillScene {
        PillScene(state: state, stage: stage)
    }
}

final class PillMotionPreferenceTests: XCTestCase {
    func testTheDemoCanReduceMotionWithoutTouchingTheSystemSetting() {
        XCTAssertTrue(PillMotionPreference.reduced.reducesMotion)
        XCTAssertFalse(PillMotionPreference.full.reducesMotion)
    }
}

private extension Array where Element == TimeInterval {
    var isStrictlyIncreasing: Bool {
        zip(self, dropFirst()).allSatisfy { $0 < $1 }
    }
}
