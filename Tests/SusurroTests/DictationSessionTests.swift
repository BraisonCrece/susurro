import XCTest
@testable import Susurro

final class DictationSessionTests: XCTestCase {
    private let reason = "Sin conexión con Groq"

    func testHoldingTheTriggerRecordsThenProcessesWhatWasSaid() {
        var dictation = StagedDictation()
        dictation.hold(for: 1)
        XCTAssertEqual(dictation.presented, [.holding(.dictation), .processing(.dictation)])
    }

    func testATapLatchesTheRecordingHandsFreeUntilTheNextTap() {
        var dictation = StagedDictation()
        dictation.tap()
        dictation.wait(5)
        XCTAssertEqual(dictation.session.state, .handsFree(.dictation))
        dictation.tap()
        XCTAssertEqual(dictation.presented, [.holding(.dictation), .handsFree(.dictation), .processing(.dictation)])
    }

    func testATapWhileProcessingIsRefusedWithoutSwallowingTheNextPress() {
        var dictation = StagedDictation()
        dictation.hold(for: 1)
        dictation.tap()
        XCTAssertEqual(dictation.session.state, .processing(.dictation))
        dictation.send(.finished)
        dictation.press()
        XCTAssertEqual(dictation.session.state, .holding(.dictation))
    }

    func testAMicrophoneThatWillNotStartRefusesThePressWithoutSwallowingTheNextOne() {
        var dictation = StagedDictation()
        dictation.microphoneStarts = false
        dictation.tap()
        XCTAssertEqual(dictation.presented, [])
        dictation.microphoneStarts = true
        dictation.press()
        XCTAssertEqual(dictation.session.state, .holding(.dictation))
    }

    func testOnlyAnIdleOrFailedSessionTakesAPressAndEveryRefusedPressEndsTheGesture() {
        var dictation = StagedDictation()
        XCTAssertEqual(dictation.session.handle(.press(.dictation)), [.startMicrophone(.dictation)])
        dictation.press()
        XCTAssertEqual(dictation.session.handle(.press(.dictation)), [.endGesture])
        dictation.release()
        XCTAssertEqual(dictation.session.state, .handsFree(.dictation))
        XCTAssertEqual(dictation.session.handle(.press(.dictation)), [.endGesture])
        dictation.tap()
        XCTAssertEqual(dictation.session.state, .processing(.dictation))
        XCTAssertEqual(dictation.session.handle(.press(.dictation)), [.endGesture])
        dictation.send(.failed(reason))
        XCTAssertEqual(dictation.session.handle(.press(.dictation)), [.startMicrophone(.dictation)])
    }

    func testAMicrophoneThatFailsToStartEndsTheGestureAndChangesNothingElse() {
        var session = DictationSession()
        XCTAssertEqual(session.handle(.microphoneFailed), [.endGesture])
        XCTAssertEqual(session.state, .idle)
    }

    func testCancellingDiscardsTheRecordingBeforeShowingTheSessionIdle() {
        var dictation = StagedDictation()
        dictation.press()
        XCTAssertEqual(dictation.session.handle(.cancel), [.discardRecording, .present(.idle)])
    }

    func testTheCancelKeyThrowsTheRecordingAwayAndTheTriggersReleaseFiresNothing() {
        var dictation = StagedDictation()
        dictation.press()
        dictation.pressCancelKey()
        dictation.wait(1)
        dictation.release()
        XCTAssertEqual(dictation.discarded, 1)
        XCTAssertEqual(dictation.presented, [.holding(.dictation), .idle])
    }

    func testAReleaseWithoutSpeechGoesStraightBackToIdle() {
        var dictation = StagedDictation()
        dictation.capturesSpeech = false
        dictation.hold(for: 1)
        XCTAssertEqual(dictation.presented, [.holding(.dictation), .idle])
    }

    func testAFailureShowsItsReasonForTwoPointFourSecondsThenGoesIdle() {
        var dictation = StagedDictation.failing(reason)
        dictation.wait(2.35)
        XCTAssertEqual(dictation.session.state, .failed(reason))
        dictation.wait(0.1)
        XCTAssertEqual(dictation.session.state, .idle)
        XCTAssertEqual(dictation.presented.suffix(2), [.failed(reason), .idle])
    }

    func testANewDictationDuringTheErrorTakesOverAndTheErrorNeverDismissesIt() {
        var dictation = StagedDictation.failing(reason)
        dictation.wait(1)
        dictation.press()
        dictation.wait(3)
        XCTAssertEqual(dictation.session.state, .holding(.dictation))
        XCTAssertEqual(dictation.presented.suffix(2), [.failed(reason), .holding(.dictation)])
    }

    func testEachFailureShowsForItsOwnFullTime() {
        var dictation = StagedDictation.failing("Groq devolvió HTTP 500")
        dictation.wait(1)
        dictation.hold(for: 0.5)
        dictation.send(.failed(reason))
        dictation.wait(2.35)
        XCTAssertEqual(dictation.session.state, .failed(reason))
        dictation.wait(0.1)
        XCTAssertEqual(dictation.session.state, .idle)
    }

    func testAPressTheMicrophoneRefusesDuringTheErrorLeavesItsDismissalOnTime() {
        var dictation = StagedDictation.failing(reason)
        dictation.wait(1)
        dictation.microphoneStarts = false
        dictation.tap()
        dictation.wait(1.25)
        XCTAssertEqual(dictation.session.state, .failed(reason))
        dictation.wait(0.1)
        XCTAssertEqual(dictation.session.state, .idle)
    }

    func testTheRecordingCapProcessesAForgottenDictationAndFreesTheTrigger() {
        var dictation = StagedDictation()
        dictation.tap()
        dictation.wait(299.8)
        XCTAssertEqual(dictation.session.state, .handsFree(.dictation))
        dictation.wait(0.2)
        XCTAssertEqual(dictation.session.state, .processing(.dictation))
        dictation.send(.finished)
        dictation.press()
        XCTAssertEqual(dictation.session.state, .holding(.dictation))
    }

    func testTheCapOfAnEarlierRecordingNeverCutsALaterOne() {
        var dictation = StagedDictation()
        dictation.hold(for: 1)
        dictation.send(.finished)
        dictation.wait(100)
        dictation.press()
        dictation.wait(299.8)
        XCTAssertEqual(dictation.session.state, .holding(.dictation))
        dictation.wait(0.4)
        XCTAssertEqual(dictation.session.state, .processing(.dictation))
    }

    func testTheCapNeverFiresOnceTheRecordingHasEnded() {
        var dictation = StagedDictation()
        dictation.hold(for: 1)
        dictation.wait(400)
        XCTAssertEqual(dictation.session.state, .processing(.dictation))
        XCTAssertEqual(dictation.presented, [.holding(.dictation), .processing(.dictation)])
    }

    func testSignalsThatDoNotFitTheStateChangeNothing() {
        var idle = DictationSession()
        for event in [DictationSession.Event.latch, .release, .cancel, .speechCaptured, .nothingCaptured,
                      .finished, .failed(reason)] {
            XCTAssertEqual(idle.handle(event), [], "\(event) while idle")
        }
        XCTAssertEqual(idle.state, .idle)
        var dictation = StagedDictation()
        dictation.hold(for: 1)
        for event in [DictationSession.Event.latch, .release, .cancel, .speechCaptured, .nothingCaptured] {
            XCTAssertEqual(dictation.session.handle(event), [], "\(event) while processing")
        }
        XCTAssertEqual(dictation.session.state, .processing(.dictation))
    }

    func testRecallingTheLastDictationPastesItAgain() {
        var dictation = StagedDictation()
        dictation.send(.recall("Nos vemos el jueves."))
        XCTAssertEqual(dictation.pasted, ["Nos vemos el jueves."])
        XCTAssertEqual(dictation.presented, [])
    }

    func testRecallingBeforeAnyDictationPastesNothingAndSaysWhyForTheErrorTime() {
        var dictation = StagedDictation()
        dictation.send(.recall(nil))
        XCTAssertEqual(dictation.pasted, [])
        XCTAssertEqual(dictation.session.state, .failed("Aún no hay dictado"))
        dictation.wait(2.45)
        XCTAssertEqual(dictation.presented, [.failed("Aún no hay dictado"), .idle])
    }

    func testRecallingDuringAnErrorPastesWithoutCuttingTheErrorShort() {
        var dictation = StagedDictation.failing(reason)
        dictation.send(.recall("Nos vemos el jueves."))
        XCTAssertEqual(dictation.pasted, ["Nos vemos el jueves."])
        XCTAssertEqual(dictation.session.state, .failed(reason))
        dictation.wait(2.45)
        XCTAssertEqual(dictation.session.state, .idle)
    }

    func testADictationUnderwayIgnoresRecallsSoNothingLandsInTheMiddleOfIt() {
        var dictation = StagedDictation()
        dictation.press()
        assertIgnoresRecalls(&dictation.session)
        dictation.release()
        assertIgnoresRecalls(&dictation.session)
        dictation.tap()
        assertIgnoresRecalls(&dictation.session)
        XCTAssertEqual(dictation.presented, [.holding(.dictation), .handsFree(.dictation), .processing(.dictation)])
    }

    private func assertIgnoresRecalls(_ session: inout DictationSession, line: UInt = #line) {
        let state = session.state
        XCTAssertEqual(session.handle(.recall("Hola")), [], "recall while \(state)", line: line)
        XCTAssertEqual(session.handle(.recall(nil)), [], "empty recall while \(state)", line: line)
        XCTAssertEqual(session.state, state, line: line)
    }
}

private struct StagedDictation {
    private struct Wake {
        let at: TimeInterval
        let order: Int
        let event: DictationSession.Event
    }

    private static let origin = Date(timeIntervalSinceReferenceDate: 5_000)

    var session = DictationSession()
    var microphoneStarts = true
    var capturesSpeech = true
    private(set) var presented: [DictationSession.State] = []
    private(set) var discarded = 0
    private(set) var pasted: [String] = []
    private var gesture = DictationGesture()
    private var now: TimeInterval = 0
    private var wakes: [Wake] = []
    private var scheduled = 0

    static func failing(_ reason: String) -> StagedDictation {
        var dictation = StagedDictation()
        dictation.hold(for: 1)
        dictation.send(.failed(reason))
        return dictation
    }

    mutating func press() {
        signal(gesture.trigger(pressed: true, at: Self.origin + now))
    }

    mutating func release() {
        signal(gesture.trigger(pressed: false, at: Self.origin + now))
    }

    mutating func tap() {
        press()
        wait(0.1)
        release()
    }

    mutating func hold(for seconds: TimeInterval) {
        press()
        wait(seconds)
        release()
    }

    mutating func pressCancelKey() {
        signal(gesture.cancelKey(pressed: true))
        signal(gesture.cancelKey(pressed: false))
    }

    mutating func send(_ event: DictationSession.Event) {
        session.handle(event).forEach { perform($0) }
    }

    mutating func wait(_ seconds: TimeInterval) {
        let end = now + seconds
        while let next = wakes.min(by: { ($0.at, $0.order) < ($1.at, $1.order) }), next.at <= end {
            wakes.removeAll { $0.order == next.order }
            now = next.at
            send(next.event)
        }
        now = end
    }

    private mutating func signal(_ signal: DictationGesture.Signal?) {
        switch signal {
        case .press(let mode): send(.press(mode))
        case .release: send(.release)
        case .latch: send(.latch)
        case .cancel: send(.cancel)
        case nil: break
        }
    }

    private mutating func perform(_ effect: DictationSession.Effect) {
        switch effect {
        case .startMicrophone(let mode): send(microphoneStarts ? .microphoneStarted(mode) : .microphoneFailed)
        case .endGesture: gesture.end()
        case .stopRecording: send(capturesSpeech ? .speechCaptured : .nothingCaptured)
        case .discardRecording: discarded += 1
        case .paste(let text): pasted.append(text)
        case .present(let state): presented.append(state)
        case .wake(let event, let delay): schedule(event, after: delay)
        }
    }

    private mutating func schedule(_ event: DictationSession.Event, after delay: TimeInterval) {
        scheduled += 1
        wakes.append(Wake(at: now + delay, order: scheduled, event: event))
    }
}
