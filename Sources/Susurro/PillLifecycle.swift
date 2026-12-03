import Foundation

struct PillLifecycle {
    enum Phase: Equatable {
        case hidden
        case shown(PillState)
        case leaving
        case dissolving
        case awaiting(PillState)
        case dissolved
    }

    enum Event: Equatable {
        case show(PillState)
        case hide
        case cancel
        case beat(PillBeat, request: Int)
        case glassFaded(request: Int)
        case glassRemoved(request: Int)
        case displayChanged
        case screensRearranged
        case panelStranded
    }

    enum Effect: Equatable {
        case placeUnderTheMouse
        case keepOnItsScreen
        case orderFront
        case announce(PillState)
        case animate(PillScene, PillCurve)
        case dissolve(PillCurve, request: Int)
        case wake(Event, after: TimeInterval)
        case orderOut
        case rebuildPanel
    }

    static let removalDeadline: TimeInterval = 1
    private static let rebuiltInFront: [Effect] = [.rebuildPanel, .keepOnItsScreen, .orderFront]

    private(set) var phase = Phase.hidden
    var reducesMotion = false
    private var scene: PillScene?
    private var request = 0
    private var hasRescuedThisReveal = false

    var isListening: Bool {
        guard case .shown(let state) = phase else { return false }
        return state.isListening
    }

    mutating func handle(_ event: Event) -> [Effect] {
        guard isCurrent(event) else { return [] }
        return switch (event, phase) {
        case (.show(let state), .shown(let shown)) where state == shown:
            []
        case (.show(let state), .hidden), (.show(let state), .shown), (.show(let state), .leaving),
             (.show(let state), .dissolved):
            reveal(state)
        case (.show(let state), .dissolving), (.show(let state), .awaiting):
            postpone(state)
        case (.hide, .shown):
            leave(choreography.hide(scene))
        case (.cancel, .shown):
            leave(choreography.cancel(scene))
        case (.hide, .awaiting), (.cancel, .awaiting):
            forgetTheAwaitedShow()
        case (.beat(let beat, _), _):
            play(beat)
        case (.glassFaded, .awaiting(let state)), (.glassRemoved, .awaiting(let state)):
            reveal(state)
        case (.glassFaded, .dissolving):
            settle()
        case (.glassRemoved, .dissolving), (.glassRemoved, .dissolved):
            orderOut()
        case (.displayChanged, .shown):
            [.keepOnItsScreen, .orderFront]
        case (.screensRearranged, .hidden):
            [.rebuildPanel]
        case (.screensRearranged, .shown):
            Self.rebuiltInFront
        case (.panelStranded, .shown) where !hasRescuedThisReveal:
            rescueTheStrandedPanel()
        default:
            []
        }
    }

    private func isCurrent(_ event: Event) -> Bool {
        switch event {
        case .beat(_, let request), .glassFaded(let request), .glassRemoved(let request): request == self.request
        case .show, .hide, .cancel, .displayChanged, .screensRearranged, .panelStranded: true
        }
    }

    private var choreography: PillChoreography {
        PillChoreography(reducesMotion: reducesMotion)
    }

    private var placement: Effect {
        phase == .hidden ? .placeUnderTheMouse : .keepOnItsScreen
    }

    private mutating func reveal(_ state: PillState) -> [Effect] {
        let arrival = [placement, .orderFront, .announce(state)]
        phase = .shown(state)
        hasRescuedThisReveal = false
        return arrival + perform(choreography.show(state, over: scene))
    }

    private mutating func rescueTheStrandedPanel() -> [Effect] {
        hasRescuedThisReveal = true
        return Self.rebuiltInFront
    }

    private mutating func leave(_ beats: [PillBeat]) -> [Effect] {
        phase = .leaving
        return perform(beats)
    }

    private mutating func postpone(_ state: PillState) -> [Effect] {
        phase = .awaiting(state)
        return []
    }

    private mutating func forgetTheAwaitedShow() -> [Effect] {
        phase = .dissolving
        return []
    }

    private mutating func settle() -> [Effect] {
        phase = .dissolved
        return []
    }

    private mutating func orderOut() -> [Effect] {
        phase = .hidden
        return [.orderOut]
    }

    private mutating func perform(_ beats: [PillBeat]) -> [Effect] {
        request += 1
        var effects: [Effect] = []
        for beat in beats {
            effects += beat.delay > 0 ? [.wake(.beat(beat, request: request), after: beat.delay)] : play(beat)
        }
        return effects
    }

    private mutating func play(_ beat: PillBeat) -> [Effect] {
        scene = beat.scene
        guard let scene else { return dissolve(on: beat.curve) }
        return [.animate(scene, beat.curve)]
    }

    private mutating func dissolve(on curve: PillCurve) -> [Effect] {
        phase = .dissolving
        return [.dissolve(curve, request: request),
                .wake(.glassFaded(request: request), after: curve.duration),
                .wake(.glassRemoved(request: request), after: Self.removalDeadline)]
    }
}
