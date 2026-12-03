import XCTest
@testable import Susurro

final class DictationGestureTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 3_000)

    func testHoldingTheTriggerDictatesAndReleasingItProcesses() {
        var gesture = DictationGesture()
        XCTAssertEqual(gesture.trigger(pressed: true, at: start), .press(.dictation))
        XCTAssertEqual(gesture.trigger(pressed: false, at: start + 0.4), .release)
    }

    func testACleanTapLatchesTheDictationHandsFree() {
        var gesture = DictationGesture()
        XCTAssertEqual(gesture.trigger(pressed: true, at: start), .press(.dictation))
        XCTAssertEqual(gesture.trigger(pressed: false, at: start + 0.39), .latch)
    }

    func testTheNextTapEndsTheLatchedDictationOnKeyDownAndItsReleaseFiresNothing() {
        var gesture = latched()
        XCTAssertEqual(gesture.trigger(pressed: true, at: start + 2), .release)
        XCTAssertNil(gesture.trigger(pressed: false, at: start + 2.1))
        XCTAssertEqual(gesture.trigger(pressed: true, at: start + 3), .press(.dictation))
    }

    func testATapThatWasAShortcutCancelsInsteadOfLatching() {
        var gesture = DictationGesture()
        _ = gesture.trigger(pressed: true, at: start)
        gesture.noticeOtherInput()
        XCTAssertEqual(gesture.trigger(pressed: false, at: start + 0.2), .cancel)
    }

    func testTheCancelKeyEndsALatchedDictationAndTheNextPressStartsAfresh() {
        var gesture = latched()
        XCTAssertEqual(gesture.cancelKey(pressed: true), .cancel)
        XCTAssertNil(gesture.cancelKey(pressed: false))
        XCTAssertEqual(gesture.trigger(pressed: true, at: start + 2), .press(.dictation))
    }

    func testTheCancelKeyEndsAHeldDictationAndTheTriggersReleaseFiresNothing() {
        var gesture = DictationGesture()
        _ = gesture.trigger(pressed: true, at: start)
        XCTAssertEqual(gesture.cancelKey(pressed: true), .cancel)
        XCTAssertNil(gesture.trigger(pressed: false, at: start + 0.2))
    }

    func testTheCancelKeyOnItsOwnIsNoneOfOurBusiness() {
        var gesture = DictationGesture()
        XCTAssertNil(gesture.cancelKey(pressed: true))
        XCTAssertNil(gesture.cancelKey(pressed: false))
    }

    func testOtherInputDuringALatchedDictationNeverCancelsIt() {
        var gesture = latched()
        gesture.noticeOtherInput()
        XCTAssertEqual(gesture.trigger(pressed: true, at: start + 2), .release)
    }

    func testEndingALatchedDictationFromOutsideLetsTheNextPressStartAfresh() {
        var gesture = latched()
        gesture.end()
        XCTAssertEqual(gesture.trigger(pressed: true, at: start + 2), .press(.dictation))
    }

    func testEndingAHeldDictationFromOutsideDrainsTheTriggersRelease() {
        var gesture = DictationGesture()
        _ = gesture.trigger(pressed: true, at: start)
        gesture.end()
        XCTAssertNil(gesture.trigger(pressed: false, at: start + 0.2))
        XCTAssertEqual(gesture.trigger(pressed: true, at: start + 1), .press(.dictation))
    }

    private func latched() -> DictationGesture {
        var gesture = DictationGesture()
        _ = gesture.trigger(pressed: true, at: start)
        _ = gesture.trigger(pressed: false, at: start + 0.2)
        return gesture
    }
}
