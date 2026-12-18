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

    // MARK: - Answer card

    func testAnAnswerThatOpensLeavesTheCardOpenAndARewriteStillEndsIdle() {
        var answer = StagedDictation()
        answer.holdCommand(for: 1)
        answer.send(.answerOpened)
        XCTAssertEqual(answer.presented, [.holding(.command), .processing(.command), .answering])
        var rewrite = StagedDictation()
        rewrite.holdCommand(for: 1)
        rewrite.send(.finished)
        XCTAssertEqual(rewrite.session.state, .idle)
    }

    func testTheCommandShortcutOverTheCardAsksAFollowUpWhoseAnswerTakesTheCard() {
        var card = StagedDictation.answering()
        card.holdCommand(for: 1)
        XCTAssertEqual(card.presented.suffix(2), [.holding(.followUp), .processing(.followUp)])
        card.send(.answerOpened)
        XCTAssertEqual(card.session.state, .answering)
        XCTAssertEqual(card.closedAnswers, 0)
    }

    func testAFollowUpGoesHandsFreeWithATapLikeTheCommandMode() {
        var card = StagedDictation.answering()
        card.tapCommand()
        card.wait(5)
        XCTAssertEqual(card.session.state, .handsFree(.followUp))
        card.tapCommand()
        XCTAssertEqual(card.session.state, .processing(.followUp))
    }

    func testTheRecordingCapAlsoStopsAForgottenFollowUp() {
        var card = StagedDictation.answering()
        card.tapCommand()
        card.wait(300.1)
        XCTAssertEqual(card.session.state, .processing(.followUp))
    }

    func testCancellingAFollowUpThrowsItAwayAndKeepsTheCardOpen() {
        var card = StagedDictation.answering()
        card.pressCommand()
        card.pressCancelKey()
        XCTAssertEqual(card.discarded, 1)
        XCTAssertEqual(card.session.state, .answering)
        XCTAssertEqual(card.closedAnswers, 0)
    }

    func testAFollowUpWithoutSpeechOrThatFailsBeforeItsAnswerKeepsTheCard() {
        var silent = StagedDictation.answering()
        silent.capturesSpeech = false
        silent.holdCommand(for: 1)
        XCTAssertEqual(silent.session.state, .answering)
        for ending in [DictationSession.Event.failed(reason), .finished] {
            var card = StagedDictation.answering()
            card.holdCommand(for: 1)
            card.send(ending)
            XCTAssertEqual(card.session.state, .answering, "\(ending)")
            XCTAssertEqual(card.presented.last, .answering, "\(ending)")
        }
    }

    func testDictatingOverTheCardClosesItsAnswerThenRecords() {
        var card = StagedDictation.answering()
        XCTAssertEqual(card.session.handle(.press(.dictation)), [.startMicrophone(.dictation)])
        XCTAssertEqual(card.session.handle(.microphoneStarted(.dictation)).prefix(2),
                       [.closeAnswer, .present(.holding(.dictation))])
        XCTAssertEqual(card.session.state, .holding(.dictation))
    }

    func testAMicrophoneThatWillNotStartLeavesTheCardAsItWas() {
        var card = StagedDictation.answering()
        card.microphoneStarts = false
        card.press()
        card.pressCommand()
        XCTAssertEqual(card.session.state, .answering)
        XCTAssertEqual(card.closedAnswers, 0)
    }

    func testClosingTheCardStopsItsAnswerAndRestsIdleWhateverItWasDoing() {
        var resting = StagedDictation.answering()
        resting.send(.answerClosed)
        XCTAssertEqual(resting.session.state, .idle)
        XCTAssertEqual(resting.closedAnswers, 1)

        var listening = StagedDictation.answering()
        listening.pressCommand()
        listening.send(.answerClosed)
        XCTAssertEqual(listening.session.state, .idle)
        XCTAssertEqual(listening.discarded, 1)
        XCTAssertEqual(listening.closedAnswers, 1)
        listening.releaseCommand()
        listening.press()
        XCTAssertEqual(listening.session.state, .holding(.dictation))

        var thinking = StagedDictation.answering()
        thinking.holdCommand(for: 1)
        thinking.send(.answerClosed)
        XCTAssertEqual(thinking.session.state, .idle)
        XCTAssertEqual(thinking.closedAnswers, 1)
    }

    func testTheOpenCardIgnoresSignalsThatDoNotFitAndOnlyACardCanClose() {
        var card = StagedDictation.answering()
        for event in [DictationSession.Event.latch, .release, .cancel, .speechCaptured, .nothingCaptured,
                      .finished, .failed(reason), .answerOpened, .recall("Hola"), .recall(nil)] {
            XCTAssertEqual(card.session.handle(event), [], "\(event) with the card open")
        }
        XCTAssertEqual(card.session.state, .answering)
        var idle = DictationSession()
        XCTAssertEqual(idle.handle(.answerClosed), [])
        XCTAssertEqual(idle.handle(.answerOpened), [])
        XCTAssertEqual(idle.state, .idle)
    }

    func testItListensWhileHoldingOrHandsFreeInEveryMode() {
        for mode in [SessionMode.dictation, .command, .followUp] {
            XCTAssertTrue(DictationSession.State.holding(mode).isListening, "holding \(mode)")
            XCTAssertTrue(DictationSession.State.handsFree(mode).isListening, "hands-free \(mode)")
            XCTAssertFalse(DictationSession.State.processing(mode).isListening, "processing \(mode)")
        }
        for state in [DictationSession.State.idle, .failed(reason), .confirmed("#42 → Hecha"), .answering] {
            XCTAssertFalse(state.isListening, "\(state)")
        }
    }

    func testItWantsQuietWhileListeningAndWhileACommandIsAnswered() {
        for mode in [SessionMode.dictation, .command, .followUp] {
            XCTAssertTrue(DictationSession.State.holding(mode).wantsQuiet, "holding \(mode)")
            XCTAssertTrue(DictationSession.State.handsFree(mode).wantsQuiet, "hands-free \(mode)")
        }
        XCTAssertTrue(DictationSession.State.processing(.command).wantsQuiet)
        XCTAssertTrue(DictationSession.State.processing(.followUp).wantsQuiet)
        for state in [DictationSession.State.processing(.dictation), .idle, .failed(reason), .confirmed("#42 → Hecha"),
                      .answering] {
            XCTAssertFalse(state.wantsQuiet, "\(state)")
        }
    }

    func testAConfirmationShowsForTwoPointSixSecondsThenGoesIdleAndAllowsInterruption() {
        var dictation = StagedDictation()
        dictation.holdCommand(for: 1)
        dictation.send(.confirmed("#148 creada en whitebox"))
        XCTAssertEqual(dictation.session.state, .confirmed("#148 creada en whitebox"))
        dictation.wait(2.55)
        XCTAssertEqual(dictation.session.state, .confirmed("#148 creada en whitebox"))
        dictation.wait(0.1)
        XCTAssertEqual(dictation.session.state, .idle)

        var interrupted = StagedDictation()
        interrupted.holdCommand(for: 1)
        interrupted.send(.confirmed("#42 → Hecha"))
        interrupted.wait(1)
        interrupted.press()
        interrupted.wait(3)
        XCTAssertEqual(interrupted.session.state, .holding(.dictation))
    }

    func testAFollowUpConfirmationClosesTheCardAndShowsTheConfirmationPill() {
        var card = StagedDictation.answering()
        card.holdCommand(for: 1)
        card.send(.confirmed("#58 → Hecha"))
        XCTAssertEqual(card.closedAnswers, 1)
        XCTAssertEqual(card.session.state, .confirmed("#58 → Hecha"))
        card.wait(2.65)
        XCTAssertEqual(card.session.state, .idle)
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
    private(set) var closedAnswers = 0
    private(set) var pasted: [String] = []
    private var gesture = DictationGesture()
    private var now: TimeInterval = 0
    private var wakes: [Wake] = []
    private var scheduled = 0

    static func answering() -> StagedDictation {
        var dictation = StagedDictation()
        dictation.holdCommand(for: 1)
        dictation.send(.answerOpened)
        return dictation
    }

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

    mutating func pressCommand() {
        signal(gesture.trigger(mode: .command, pressed: true, at: Self.origin + now))
    }

    mutating func releaseCommand() {
        signal(gesture.trigger(mode: .command, pressed: false, at: Self.origin + now))
    }

    mutating func tapCommand() {
        pressCommand()
        wait(0.1)
        releaseCommand()
    }

    mutating func holdCommand(for seconds: TimeInterval) {
        pressCommand()
        wait(seconds)
        releaseCommand()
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
        case .closeAnswer: closedAnswers += 1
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
