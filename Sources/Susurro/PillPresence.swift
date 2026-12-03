enum OverlayMode { case recording, processing }

struct PillPresence {
    enum State: Equatable {
        case hidden
        case shown(OverlayMode)
        case hiding(token: Int)
    }

    enum Event {
        case show(OverlayMode)
        case hide
        case hideFinished(token: Int)
        case displayEnvironmentChanged
    }

    enum Effect: Equatable {
        case present
        case fadeOut(token: Int)
        case orderOut
        case nothing
    }

    private(set) var state = State.hidden
    private var lastHideToken = 0

    var isShown: Bool {
        if case .shown = state { return true }
        return false
    }

    mutating func handle(_ event: Event) -> Effect {
        switch (event, state) {
        case (.show(let mode), _):
            state = .shown(mode)
            return .present
        case (.hide, .shown):
            lastHideToken += 1
            state = .hiding(token: lastHideToken)
            return .fadeOut(token: lastHideToken)
        case (.hideFinished(let finished), .hiding(let current)) where finished == current:
            state = .hidden
            return .orderOut
        case (.displayEnvironmentChanged, .shown):
            return .present
        default:
            return .nothing
        }
    }
}
