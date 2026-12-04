import XCTest
@testable import Susurro

final class PillLifecycleTests: XCTestCase {
    private let failure = PillState.failed("Sin conexión con Groq")

    func testShowingAHiddenPillPlacesItUnderTheMouseOrdersItInAndAnnouncesIt() {
        var pill = StagedPill()
        pill.send(.show(.holding))
        XCTAssertEqual(pill.placements, 1)
        XCTAssertTrue(pill.isOrderedIn)
        XCTAssertEqual(pill.announcements, [.holding])
        pill.wait(1)
        XCTAssertEqual(pill.scene, PillScene(state: .holding))
        XCTAssertEqual(pill.lifecycle.phase, .shown(.holding))
    }

    func testTheAppearBudsThenFormsThenLightsTheInkOnItsBeats() {
        var pill = StagedPill()
        pill.send(.show(.holding))
        XCTAssertEqual(pill.scene, PillScene(state: .holding, stage: .budding))
        pill.wait(0.1)
        XCTAssertEqual(pill.scene, PillScene(state: .holding, stage: .forming))
        pill.wait(0.15)
        XCTAssertEqual(pill.scene, PillScene(state: .holding))
    }

    func testHidingOrdersThePanelOutOnceTheGlassIsGone() {
        var pill = StagedPill.showing(.holding)
        pill.send(.hide)
        pill.wait(0.3)
        XCTAssertTrue(pill.isOrderedIn)
        XCTAssertEqual(pill.lifecycle.phase, .dissolving)
        pill.wait(2)
        XCTAssertFalse(pill.isOrderedIn)
        XCTAssertEqual(pill.orderOuts, 1)
        XCTAssertNil(pill.scene)
        XCTAssertEqual(pill.lifecycle.phase, .hidden)
    }

    func testThePanelStaysOrderedInUntilTheDissolveReportsItsGlassRemovedSoNoFrameIsCut() {
        var pill = StagedPill.showing(.holding, removalLatency: 0.2)
        pill.send(.hide)
        pill.wait(0.5)
        XCTAssertTrue(pill.isOrderedIn)
        XCTAssertEqual(pill.lifecycle.phase, .dissolved)
        pill.wait(0.1)
        XCTAssertFalse(pill.isOrderedIn)
    }

    func testTheDeadlineOrdersThePanelOutWhenTheDissolveNeverReportsBack() {
        var pill = StagedPill.showing(.holding, removalLatency: nil)
        pill.send(.hide)
        pill.wait(1.07)
        XCTAssertTrue(pill.isOrderedIn)
        pill.wait(0.02)
        XCTAssertFalse(pill.isOrderedIn)
        XCTAssertEqual(pill.orderOuts, 1)
        pill.wait(2)
        XCTAssertEqual(pill.orderOuts, 1)
    }

    func testEveryHideOrCancelAtAnyMomentOfAnyAppearEndsWithThePanelOrderedOutOnce() {
        for reducesMotion in [false, true] {
            for exit in [PillLifecycle.Event.hide, .cancel] {
                for state in [PillState.holding, .handsFree, .processing, failure] {
                    for moment in [0, 0.05, 0.1, 0.15, 0.25, 1] {
                        var pill = StagedPill(reducesMotion: reducesMotion)
                        pill.send(.show(state))
                        pill.wait(moment)
                        pill.send(exit)
                        pill.wait(2)
                        let run = "\(exit) \(moment) s into \(state), reducing motion: \(reducesMotion)"
                        XCTAssertFalse(pill.isOrderedIn, run)
                        XCTAssertEqual(pill.orderOuts, 1, run)
                        XCTAssertEqual(pill.dissolves, 1, run)
                        XCTAssertNil(pill.scene, run)
                        XCTAssertEqual(pill.lifecycle.phase, .hidden, run)
                    }
                }
            }
        }
    }

    func testShowingDuringTheLeavingBeatLightsTheInkAgainOnTheGlassThatIsStillThere() {
        var pill = StagedPill.showing(.holding)
        pill.send(.hide)
        pill.wait(0.04)
        pill.send(.show(.holding))
        pill.wait(2)
        XCTAssertEqual(pill.scene, PillScene(state: .holding))
        XCTAssertTrue(pill.isOrderedIn)
        XCTAssertEqual(pill.dissolves, 0)
        XCTAssertEqual(pill.orderOuts, 0)
        XCTAssertEqual(pill.announcements, [.holding, .holding])
    }

    func testShowingDuringTheDissolveWaitsForTheGlassToFadeThenBudsWhereThePanelStands() {
        var pill = StagedPill.showing(.holding)
        pill.send(.hide)
        pill.wait(0.2)
        pill.send(.show(.handsFree))
        XCTAssertEqual(pill.lifecycle.phase, .awaiting(.handsFree))
        pill.wait(0.17)
        XCTAssertNil(pill.scene)
        pill.wait(0.02)
        XCTAssertEqual(pill.scene, PillScene(state: .handsFree, stage: .budding))
        pill.wait(2)
        XCTAssertEqual(pill.scene, PillScene(state: .handsFree))
        XCTAssertEqual(pill.lifecycle.phase, .shown(.handsFree))
        XCTAssertEqual(pill.placements, 1)
        XCTAssertEqual(pill.orderOuts, 0)
        XCTAssertEqual(pill.announcements, [.holding, .handsFree])
    }

    func testShowingOnceTheGlassHasFadedBudsAtOnceWithoutWaitingForTheRemovalReport() {
        var pill = StagedPill.showing(.holding, removalLatency: 0.3)
        pill.send(.hide)
        pill.wait(0.45)
        XCTAssertEqual(pill.lifecycle.phase, .dissolved)
        pill.send(.show(.holding))
        XCTAssertEqual(pill.scene, PillScene(state: .holding, stage: .budding))
        pill.wait(2)
        XCTAssertEqual(pill.scene, PillScene(state: .holding))
        XCTAssertEqual(pill.placements, 1)
        XCTAssertEqual(pill.orderOuts, 0)
    }

    func testAShowDuringTheDissolveThatIsHiddenAgainLetsThePanelGo() {
        var pill = StagedPill.showing(.holding)
        pill.send(.hide)
        pill.wait(0.2)
        pill.send(.show(.holding))
        pill.send(.cancel)
        XCTAssertEqual(pill.lifecycle.phase, .dissolving)
        pill.wait(2)
        XCTAssertFalse(pill.isOrderedIn)
        XCTAssertEqual(pill.orderOuts, 1)
        XCTAssertEqual(pill.announcements, [.holding])
    }

    func testCancellingThenShowingAtOnceTakesTheFlattenedBarsBackToListening() {
        var pill = StagedPill.showing(.holding)
        pill.send(.cancel)
        XCTAssertEqual(pill.scene, PillScene(state: .holding, isFlattened: true))
        pill.send(.show(.holding))
        pill.wait(2)
        XCTAssertEqual(pill.scene, PillScene(state: .holding))
        XCTAssertEqual(pill.dissolves, 0)
        XCTAssertEqual(pill.orderOuts, 0)
    }

    func testCancellingThenShowingDuringTheQuickExitRecoversAtEveryMoment() {
        for moment in [0.05, 0.14, 0.2, 0.3, 0.4] {
            var pill = StagedPill.showing(.holding)
            pill.send(.cancel)
            pill.wait(moment)
            pill.send(.show(.holding))
            pill.wait(2)
            XCTAssertEqual(pill.scene, PillScene(state: .holding), "show \(moment) s after the cancel")
            XCTAssertTrue(pill.isOrderedIn, "show \(moment) s after the cancel")
            XCTAssertEqual(pill.orderOuts, 0, "show \(moment) s after the cancel")
        }
    }

    func testHidingTwiceKeepsTheExitAlreadyRunning() {
        var pill = StagedPill.showing(.processing)
        pill.send(.hide)
        pill.wait(0.04)
        XCTAssertEqual(pill.lifecycle.handle(.hide), [])
        XCTAssertEqual(pill.lifecycle.handle(.cancel), [])
        pill.wait(0.2)
        XCTAssertEqual(pill.lifecycle.handle(.hide), [])
        pill.wait(2)
        XCTAssertEqual(pill.dissolves, 1)
        XCTAssertEqual(pill.orderOuts, 1)
    }

    func testShowingTheStateItAlreadyShowsChangesNothingEvenMidAppear() {
        var pill = StagedPill()
        pill.send(.show(.holding))
        pill.wait(0.05)
        XCTAssertEqual(pill.lifecycle.handle(.show(.holding)), [])
        pill.wait(0.05)
        XCTAssertEqual(pill.scene, PillScene(state: .holding, stage: .forming))
        pill.wait(1)
        XCTAssertEqual(pill.lifecycle.handle(.show(.holding)), [])
        XCTAssertEqual(pill.announcements, [.holding])
    }

    func testANewDictationTakesOverAnErrorWithoutLeaving() {
        var pill = StagedPill.showing(.processing)
        pill.send(.show(failure))
        pill.wait(1)
        XCTAssertEqual(pill.scene, PillScene(state: failure))
        pill.send(.show(.holding))
        pill.wait(1)
        XCTAssertEqual(pill.scene, PillScene(state: .holding))
        XCTAssertEqual(pill.announcements, [.processing, failure, .holding])
        XCTAssertEqual(pill.dissolves, 0)
        XCTAssertEqual(pill.orderOuts, 0)
    }

    func testALateRemovalReportFromTheDissolveBeforeAShowIsIgnored() {
        var pill = StagedPill.showing(.holding, removalLatency: 0.1)
        pill.send(.hide)
        pill.wait(0.2)
        pill.send(.show(.holding))
        pill.wait(2)
        XCTAssertTrue(pill.isOrderedIn)
        XCTAssertEqual(pill.orderOuts, 0)
        XCTAssertEqual(pill.scene, PillScene(state: .holding))
    }

    func testAnEarlierDissolvesDeadlineNeverOrdersOutAPillShownSince() {
        var pill = StagedPill.showing(.holding)
        pill.send(.hide)
        pill.wait(0.6)
        XCTAssertFalse(pill.isOrderedIn)
        pill.send(.show(.holding))
        pill.wait(2)
        XCTAssertTrue(pill.isOrderedIn)
        XCTAssertEqual(pill.orderOuts, 1)
        XCTAssertEqual(pill.placements, 2)
    }

    func testHidingOrCancellingAHiddenPillDoesNothing() {
        var lifecycle = PillLifecycle()
        XCTAssertEqual(lifecycle.handle(.hide), [])
        XCTAssertEqual(lifecycle.handle(.cancel), [])
        XCTAssertEqual(lifecycle.phase, .hidden)
    }

    func testThePanelIsOrderedInExactlyWhileThePillIsOnScreen() {
        var pill = StagedPill()
        let script: [(PillLifecycle.Event, TimeInterval)] = [
            (.show(.holding), 0.05), (.hide, 0.1), (.show(.handsFree), 0.5), (.show(.processing), 0.3),
            (.show(failure), 0.2), (.hide, 0.25), (.show(.holding), 0.02), (.cancel, 0.3),
            (.show(.holding), 1), (.cancel, 0.14), (.show(.holding), 0.4), (.hide, 2),
        ]
        var orderOuts = 0
        for (event, pause) in script {
            pill.send(event)
            for _ in 0..<Int(pause * 100) {
                pill.wait(0.01)
                XCTAssertEqual(pill.isOrderedIn, pill.lifecycle.phase != .hidden, "\(event) +\(pill.now) s")
                if pill.orderOuts != orderOuts {
                    XCTAssertEqual(pill.orderOuts, orderOuts + 1)
                    XCTAssertEqual(pill.lifecycle.phase, .hidden)
                    orderOuts = pill.orderOuts
                }
            }
        }
        XCTAssertFalse(pill.isOrderedIn)
    }

    func testDisplayChangesKeepAShownPillOnItsScreenAndInFront() {
        var pill = StagedPill.showing(.processing)
        XCTAssertEqual(pill.lifecycle.handle(.displayChanged), [.keepOnItsScreen, .orderFront])
        XCTAssertEqual(pill.lifecycle.phase, .shown(.processing))
    }

    func testDisplayChangesLeaveAHiddenOrLeavingPillAlone() {
        var lifecycle = PillLifecycle()
        XCTAssertEqual(lifecycle.handle(.displayChanged), [])
        var pill = StagedPill.showing(.holding)
        pill.send(.hide)
        XCTAssertEqual(pill.lifecycle.handle(.displayChanged), [])
        pill.wait(0.2)
        XCTAssertEqual(pill.lifecycle.handle(.displayChanged), [])
    }

    func testAPillWhoseScreenWasUnpluggedWhileLeavingComesBackOnAScreenThatExists() {
        for (moment, phase) in [(0.04, PillLifecycle.Phase.leaving), (0.2, .dissolving), (0.45, .dissolved)] {
            var pill = StagedPill.showing(.holding, removalLatency: 0.3)
            pill.send(.hide)
            pill.wait(moment)
            XCTAssertEqual(pill.lifecycle.phase, phase)
            pill.unplugItsScreen()
            pill.send(.displayChanged)
            pill.send(.show(.holding))
            pill.wait(2)
            XCTAssertTrue(pill.isOnAScreen, "unplugged while \(phase)")
        }
    }

    func testAPillWaitingForItsGlassToFadeWhenItsScreenIsUnpluggedBudsOnAScreenThatExists() {
        var pill = StagedPill.showing(.holding)
        pill.send(.hide)
        pill.wait(0.2)
        pill.send(.show(.handsFree))
        pill.unplugItsScreen()
        pill.send(.displayChanged)
        pill.wait(2)
        XCTAssertEqual(pill.lifecycle.phase, .shown(.handsFree))
        XCTAssertTrue(pill.isOnAScreen)
    }

    func testRearrangedScreensRebuildAHiddenPanelSoTheNextRevealStartsOnAFreshOne() {
        var pill = StagedPill()
        pill.send(.screensRearranged)
        XCTAssertEqual(pill.rebuilds, 1)
        XCTAssertFalse(pill.isOrderedIn)
        XCTAssertEqual(pill.lifecycle.phase, .hidden)
    }

    func testRearrangedScreensRebuildAShownPanelAndBringItBackInFrontOnItsScreen() {
        var pill = StagedPill.showing(.processing)
        pill.unplugItsScreen()
        XCTAssertEqual(pill.lifecycle.handle(.screensRearranged), [.rebuildPanel, .keepOnItsScreen, .orderFront])
        pill.send(.screensRearranged)
        XCTAssertTrue(pill.isOrderedIn)
        XCTAssertTrue(pill.isOnAScreen)
        XCTAssertEqual(pill.lifecycle.phase, .shown(.processing))
    }

    func testRearrangedScreensLeaveALeavingPillForTheNextRevealToPlace() {
        for (moment, phase) in [(0.04, PillLifecycle.Phase.leaving), (0.2, .dissolving), (0.45, .dissolved)] {
            var pill = StagedPill.showing(.holding, removalLatency: 0.3)
            pill.send(.hide)
            pill.wait(moment)
            XCTAssertEqual(pill.lifecycle.phase, phase)
            XCTAssertEqual(pill.lifecycle.handle(.screensRearranged), [], "rearranged while \(phase)")
        }
        var pill = StagedPill.showing(.holding)
        pill.send(.hide)
        pill.wait(0.2)
        pill.send(.show(.handsFree))
        XCTAssertEqual(pill.lifecycle.handle(.screensRearranged), [])
    }

    func testAStrandedShownPanelIsRebuiltInFrontOnItsScreen() {
        var pill = StagedPill.showing(.holding)
        XCTAssertEqual(pill.lifecycle.handle(.panelStranded), [.rebuildPanel, .keepOnItsScreen, .orderFront])
        XCTAssertEqual(pill.lifecycle.phase, .shown(.holding))
    }

    func testAPanelStrandedAgainInTheSameRevealIsLeftAloneSoALockedScreenCannotLoop() {
        var pill = StagedPill.showing(.holding)
        pill.send(.panelStranded)
        pill.wait(0.35)
        XCTAssertEqual(pill.lifecycle.handle(.panelStranded), [])
        XCTAssertEqual(pill.rebuilds, 1)
        XCTAssertTrue(pill.isOrderedIn)
    }

    func testEveryNewRevealMayRescueAStrandedPanelOnceMore() {
        var pill = StagedPill.showing(.holding)
        pill.send(.panelStranded)
        pill.send(.show(.processing))
        pill.wait(1)
        pill.send(.panelStranded)
        pill.send(.panelStranded)
        pill.send(.hide)
        pill.wait(2)
        pill.send(.show(.holding))
        pill.wait(1)
        pill.send(.panelStranded)
        XCTAssertEqual(pill.rebuilds, 3)
        XCTAssertTrue(pill.isOrderedIn)
    }

    func testAStrandedReportForAPillThatIsNotShownChangesNothing() {
        var lifecycle = PillLifecycle()
        XCTAssertEqual(lifecycle.handle(.panelStranded), [])
        var pill = StagedPill.showing(.holding, removalLatency: 0.3)
        pill.send(.hide)
        for moment in [0.04, 0.16, 0.25] {
            pill.wait(moment)
            XCTAssertEqual(pill.lifecycle.handle(.panelStranded), [], "stranded while \(pill.lifecycle.phase)")
        }
        pill.send(.show(.handsFree))
        pill.send(.hide)
        pill.wait(0.2)
        pill.send(.show(.holding))
        XCTAssertEqual(pill.lifecycle.phase, .awaiting(.holding))
        XCTAssertEqual(pill.lifecycle.handle(.panelStranded), [])
    }

    func testEveryRevealChecksItsScreenEvenWhenTheDisplayNoticeNeverArrived() {
        var pill = StagedPill.showing(.holding)
        pill.unplugItsScreen()
        pill.send(.show(.processing))
        XCTAssertTrue(pill.isOnAScreen)
    }

    func testRevealsKeepThePillOnItsScreenWhileThatScreenExists() {
        var pill = StagedPill.showing(.holding)
        for state in [PillState.handsFree, .processing, failure] {
            pill.send(.show(state))
            pill.wait(0.5)
        }
        pill.send(.hide)
        pill.wait(0.04)
        pill.send(.show(.holding))
        pill.wait(0.2)
        pill.send(.hide)
        pill.wait(0.2)
        pill.send(.show(.holding))
        pill.wait(2)
        XCTAssertEqual(pill.placements, 1)
        XCTAssertTrue(pill.isOnAScreen)
    }

    func testOnlyAPillThatShowsHoldingOrHandsFreeHearsTheVoice() {
        for (state, hears) in [(PillState.holding, true), (.handsFree, true), (.processing, false), (failure, false)] {
            XCTAssertEqual(StagedPill.showing(state).lifecycle.isListening, hears, "\(state)")
        }
        var pill = StagedPill.showing(.holding)
        pill.send(.hide)
        XCTAssertFalse(pill.lifecycle.isListening)
        pill.wait(0.2)
        pill.send(.show(.holding))
        XCTAssertFalse(pill.lifecycle.isListening)
        pill.wait(2)
        XCTAssertTrue(pill.lifecycle.isListening)
        XCTAssertFalse(PillLifecycle().isListening)
    }

    func testEveryNewStateIsAnnouncedOnce() {
        var pill = StagedPill()
        for state in [PillState.holding, .handsFree, .handsFree, .processing, .processing, failure] {
            pill.send(.show(state))
            pill.wait(0.5)
        }
        XCTAssertEqual(pill.announcements, [.holding, .handsFree, .processing, failure])
    }
}

final class PillCardLifecycleTests: XCTestCase {
    private let card = PillState.answering(CGSize(width: 260, height: 76))
    private let taller = PillState.answering(CGSize(width: 440, height: 136))
    private let tallest = PillState.answering(CGSize(width: 440, height: 360))

    func testOpeningTheCardKeepsThePillOnItsScreenInFrontWithoutAnnouncingIt() {
        var pill = StagedPill.showing(.processing)
        pill.send(.show(card))
        pill.wait(1)
        XCTAssertEqual(pill.scene, PillScene(state: card))
        XCTAssertEqual(pill.lifecycle.phase, .shown(card))
        XCTAssertEqual(pill.placements, 1)
        XCTAssertEqual(pill.announcements, [.processing])
        XCTAssertTrue(pill.isOrderedIn)
    }

    func testANewSizeOnlyResizesTheOpenCard() {
        var pill = StagedPill.showing(.processing)
        pill.send(.show(card))
        pill.wait(1)
        XCTAssertEqual(pill.lifecycle.handle(.show(taller)), [.animate(PillScene(state: taller), .spring(0.35))])
        XCTAssertEqual(pill.lifecycle.phase, .shown(taller))
    }

    func testASizeThatArrivesWhileTheCardOpensIsTheSizeItOpensTo() {
        for moment in [0.0, 0.03, 0.1, 0.2, 0.3] {
            var pill = StagedPill.showing(.processing)
            pill.send(.show(card))
            pill.wait(moment)
            pill.send(.show(taller))
            pill.send(.show(tallest))
            let resized = pill.history.count
            pill.wait(1)
            XCTAssertEqual(pill.scene, PillScene(state: tallest), "resized \(moment) s into the opening")
            XCTAssertFalse(pill.history[resized...].contains { $0?.state != tallest }, "resized \(moment) s into the opening")
            XCTAssertEqual(pill.placements, 1)
            XCTAssertEqual(pill.announcements, [.processing])
        }
    }

    func testClosingTheCardOrdersThePanelOutOnceTheGlassIsGone() {
        var pill = StagedPill.showing(.processing)
        pill.send(.show(card))
        pill.wait(1)
        pill.send(.hide)
        XCTAssertEqual(pill.scene, PillScene(state: card, stage: .leaving))
        pill.wait(0.1)
        XCTAssertEqual(pill.scene, PillScene(state: .processing, stage: .leaving))
        pill.wait(2)
        XCTAssertFalse(pill.isOrderedIn)
        XCTAssertEqual(pill.orderOuts, 1)
        XCTAssertEqual(pill.lifecycle.phase, .hidden)
    }

    func testEveryCloseAtAnyMomentOfTheOpeningEndsWithThePanelOrderedOutOnceAndNoCardLeft() {
        for reducesMotion in [false, true] {
            for exit in [PillLifecycle.Event.hide, .cancel] {
                for moment in [0, 0.05, 0.1, 0.2, 0.3, 1] {
                    var pill = StagedPill(reducesMotion: reducesMotion)
                    pill.send(.show(.processing))
                    pill.wait(1)
                    pill.send(.show(card))
                    pill.wait(moment)
                    pill.send(exit)
                    let closed = pill.history.count
                    pill.wait(2)
                    let run = "\(exit) \(moment) s into the opening, reducing motion: \(reducesMotion)"
                    XCTAssertFalse(pill.isOrderedIn, run)
                    XCTAssertEqual(pill.orderOuts, 1, run)
                    XCTAssertEqual(pill.lifecycle.phase, .hidden, run)
                    XCTAssertFalse(pill.history[closed...].contains { $0?.stage == .forming || $0?.stage == .shown }, run)
                }
            }
        }
    }

    func testReaskingWhileTheClosedCardDissolvesIgnoresTheOldDissolvesReports() {
        var pill = StagedPill.showing(.processing, removalLatency: 0.1)
        pill.send(.show(card))
        pill.wait(1)
        pill.send(.hide)
        pill.wait(0.25)
        XCTAssertEqual(pill.lifecycle.phase, .dissolving)
        pill.send(.show(taller))
        pill.wait(2)
        XCTAssertTrue(pill.isOrderedIn)
        XCTAssertEqual(pill.orderOuts, 0)
        XCTAssertEqual(pill.scene, PillScene(state: taller))
    }

    func testOnlyAShownCardTakesTheMouseAndTheKeyboard() {
        var pill = StagedPill.showing(.processing)
        XCTAssertFalse(pill.lifecycle.showsCard)
        pill.send(.show(card))
        XCTAssertTrue(pill.lifecycle.showsCard)
        pill.wait(1)
        pill.send(.hide)
        XCTAssertFalse(pill.lifecycle.showsCard)
        pill.wait(2)
        XCTAssertFalse(pill.lifecycle.showsCard)
    }
}

private struct StagedPill {
    private struct Wake {
        let at: TimeInterval
        let order: Int
        let event: PillLifecycle.Event
    }

    var lifecycle = PillLifecycle()
    private(set) var now: TimeInterval = 0
    private(set) var isOrderedIn = false
    private(set) var isOnAScreen = true
    private(set) var placements = 0
    private(set) var orderOuts = 0
    private(set) var dissolves = 0
    private(set) var rebuilds = 0
    private(set) var scene: PillScene? {
        didSet { history.append(scene) }
    }
    private(set) var history: [PillScene?] = []
    private(set) var announcements: [PillState] = []
    private let removalLatency: TimeInterval?
    private var wakes: [Wake] = []
    private var scheduled = 0

    init(reducesMotion: Bool = false, removalLatency: TimeInterval? = 0.02) {
        lifecycle.reducesMotion = reducesMotion
        self.removalLatency = removalLatency
    }

    static func showing(_ state: PillState, removalLatency: TimeInterval? = 0.02) -> StagedPill {
        var pill = StagedPill(removalLatency: removalLatency)
        pill.send(.show(state))
        pill.wait(1)
        return pill
    }

    mutating func send(_ event: PillLifecycle.Event) {
        lifecycle.handle(event).forEach { perform($0) }
    }

    mutating func unplugItsScreen() {
        isOnAScreen = false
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

    private mutating func perform(_ effect: PillLifecycle.Effect) {
        switch effect {
        case .placeUnderTheMouse: placeUnderTheMouse()
        case .keepOnItsScreen: if !isOnAScreen { placeUnderTheMouse() }
        case .orderFront: isOrderedIn = true
        case .announce(let state): announcements.append(state)
        case .animate(let next, _): scene = next
        case .dissolve(let curve, let request): dissolve(on: curve, for: request)
        case .wake(let event, let delay): schedule(event, after: delay)
        case .orderOut:
            isOrderedIn = false
            orderOuts += 1
        case .rebuildPanel:
            isOrderedIn = false
            rebuilds += 1
        }
    }

    private mutating func placeUnderTheMouse() {
        placements += 1
        isOnAScreen = true
    }

    private mutating func dissolve(on curve: PillCurve, for request: Int) {
        scene = nil
        dissolves += 1
        guard let removalLatency else { return }
        schedule(.glassRemoved(request: request), after: curve.duration + removalLatency)
    }

    private mutating func schedule(_ event: PillLifecycle.Event, after delay: TimeInterval) {
        scheduled += 1
        wakes.append(Wake(at: now + delay, order: scheduled, event: event))
    }
}
