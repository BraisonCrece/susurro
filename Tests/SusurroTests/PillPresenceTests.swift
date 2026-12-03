import XCTest
@testable import Susurro

final class PillPresenceTests: XCTestCase {
    func testShowingAHiddenPillPresentsIt() {
        var presence = PillPresence()
        XCTAssertEqual(presence.handle(.show(.recording)), .present)
        XCTAssertEqual(presence.state, .shown(.recording))
    }

    func testHidingFadesThePillOutAndOrdersItOutWhenTheFadeFinishes() throws {
        var presence = PillPresence.after(.show(.recording))
        let token = try XCTUnwrap(presence.hide())
        XCTAssertEqual(presence.state, .hiding(token: token))
        XCTAssertEqual(presence.handle(.hideFinished(token: token)), .orderOut)
        XCTAssertEqual(presence.state, .hidden)
    }

    func testShowingWhileHidingCancelsTheHide() throws {
        var presence = PillPresence.after(.show(.recording))
        let token = try XCTUnwrap(presence.hide())
        XCTAssertEqual(presence.handle(.show(.recording)), .present)
        XCTAssertEqual(presence.handle(.hideFinished(token: token)), .nothing)
        XCTAssertEqual(presence.state, .shown(.recording))
    }

    func testAStaleHideFinishedDoesNothing() throws {
        var presence = PillPresence.after(.show(.recording))
        let stale = try XCTUnwrap(presence.hide())
        _ = presence.handle(.show(.recording))
        let current = try XCTUnwrap(presence.hide())
        XCTAssertNotEqual(stale, current)
        XCTAssertEqual(presence.handle(.hideFinished(token: stale)), .nothing)
        XCTAssertEqual(presence.state, .hiding(token: current))
    }

    func testHidingAHiddenPillDoesNothing() {
        var presence = PillPresence()
        XCTAssertEqual(presence.handle(.hide), .nothing)
        XCTAssertEqual(presence.state, .hidden)
    }

    func testHidingAgainKeepsTheFadeAlreadyRunning() throws {
        var presence = PillPresence.after(.show(.recording))
        let token = try XCTUnwrap(presence.hide())
        XCTAssertEqual(presence.handle(.hide), .nothing)
        XCTAssertEqual(presence.state, .hiding(token: token))
    }

    func testDisplayChangesReassertAShownPill() {
        var presence = PillPresence.after(.show(.processing))
        XCTAssertEqual(presence.handle(.displayEnvironmentChanged), .present)
        XCTAssertEqual(presence.state, .shown(.processing))
    }

    func testDisplayChangesLeaveAHiddenPillAlone() {
        var presence = PillPresence()
        XCTAssertEqual(presence.handle(.displayEnvironmentChanged), .nothing)
        XCTAssertEqual(presence.state, .hidden)
    }

    func testDisplayChangesLeaveAHidingPillAlone() throws {
        var presence = PillPresence.after(.show(.recording))
        let token = try XCTUnwrap(presence.hide())
        XCTAssertEqual(presence.handle(.displayEnvironmentChanged), .nothing)
        XCTAssertEqual(presence.state, .hiding(token: token))
    }

    func testProcessingAfterRecordingStaysShown() {
        var presence = PillPresence.after(.show(.recording))
        XCTAssertEqual(presence.handle(.show(.processing)), .present)
        XCTAssertEqual(presence.state, .shown(.processing))
    }
}

private extension PillPresence {
    static func after(_ events: Event...) -> PillPresence {
        var presence = PillPresence()
        for event in events { _ = presence.handle(event) }
        return presence
    }

    mutating func hide() -> Int? {
        guard case .fadeOut(let token) = handle(.hide) else { return nil }
        return token
    }
}
