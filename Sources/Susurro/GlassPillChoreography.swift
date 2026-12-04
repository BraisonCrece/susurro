import AppKit

enum PillCurve: Equatable {
    case spring(TimeInterval)
    case easeOut(TimeInterval)
    case easeInOut(TimeInterval)

    var duration: TimeInterval {
        switch self {
        case .spring(let duration), .easeOut(let duration), .easeInOut(let duration): duration
        }
    }
}

struct PillBeat: Equatable {
    var delay: TimeInterval = 0
    let scene: PillScene?
    let curve: PillCurve
}

struct PillChoreography {
    private struct Exit {
        static let gentle = Exit(unInking: .spring(0.15), clearsIn: 0.08, dematerializing: .easeOut(0.3))
        static let hurried = Exit(unInking: .spring(0.1), clearsIn: 0.05, dematerializing: .easeOut(0.22))

        let unInking: PillCurve
        let clearsIn: TimeInterval
        let dematerializing: PillCurve
    }

    private static let crossfade = PillCurve.easeInOut(0.15)
    private static let materializing = PillCurve.spring(0.35)
    private static let spreading = PillCurve.spring(0.4)
    private static let inking = PillCurve.spring(0.25)
    private static let morphing = PillCurve.spring(0.4)
    private static let swapping = PillCurve.spring(0.3)
    private static let flattening = PillCurve.easeOut(0.12)
    private static let opening = PillCurve.spring(0.42)
    private static let resizing = PillCurve.spring(0.35)
    private static let jumping = PillCurve.easeOut(0)
    private static let closing = PillCurve.spring(0.3)
    private static let buddingTime: TimeInterval = 0.09
    private static let formingTime: TimeInterval = 0.12
    private static let openingTime: TimeInterval = 0.08
    /// The words arrive when the glass is nearly formed, 0.2 s into its opening.
    private static let wordsTime: TimeInterval = 0.28
    private static let closingTime: TimeInterval = 0.06
    private static let closedTime: TimeInterval = 0.2

    let reducesMotion: Bool

    func show(_ state: PillState, over scene: PillScene?) -> [PillBeat] {
        guard let scene else { return appearing(state) }
        if state.isAnswer, scene.state.isAnswer { return [resize(scene, to: state)] }
        guard !reducesMotion else { return [crossfading(to: state)] }
        if state.isAnswer { return opening(state, over: scene) }
        switch scene.stage {
        case .budding: return forming(state, on: Self.spreading)
        case .forming where !Self.crossesWords(from: scene, to: state): return [PillBeat(scene: PillScene(state: state), curve: Self.inking)]
        case .forming, .shown, .leaving: return changing(scene, to: state)
        }
    }

    /// A card that is closing comes back with its words.
    func resize(_ card: PillScene, to state: PillState) -> PillBeat {
        let stage = card.stage == .leaving ? .shown : card.stage
        return PillBeat(scene: PillScene(state: state, stage: stage), curve: reducesMotion ? Self.jumping : Self.resizing)
    }

    func hide(_ scene: PillScene?) -> [PillBeat] {
        leaving(scene, .gentle)
    }

    func cancel(_ scene: PillScene?) -> [PillBeat] {
        guard let flat = scene?.flattened, !reducesMotion, flat.stage != .budding, !flat.state.isAnswer else { return hide(scene) }
        let flattening = PillBeat(scene: flat, curve: Self.flattening)
        return [flattening] + leaving(flat, .hurried).map { $0.delayed(by: Self.flattening.duration) }
    }

    private func appearing(_ state: PillState) -> [PillBeat] {
        guard !reducesMotion else { return [crossfading(to: state)] }
        guard state.isListening else { return forming(state, on: Self.materializing) }
        let budding = PillBeat(scene: PillScene(state: state, stage: .budding), curve: Self.materializing)
        return [budding] + forming(state, on: Self.spreading).map { $0.delayed(by: Self.buddingTime) }
    }

    private func crossfading(to state: PillState) -> PillBeat {
        PillBeat(scene: PillScene(state: state), curve: Self.crossfade)
    }

    private static func crossesWords(from scene: PillScene, to state: PillState) -> Bool {
        scene.state.isFailure || scene.state.isAnswer || state.isFailure
    }

    private func opening(_ card: PillState, over scene: PillScene) -> [PillBeat] {
        [PillBeat(scene: scene.leaving, curve: Exit.gentle.unInking),
         PillBeat(delay: Self.openingTime, scene: PillScene(state: card, stage: .forming), curve: Self.opening),
         PillBeat(delay: Self.wordsTime, scene: PillScene(state: card), curve: Self.inking)]
    }

    private func closing(_ card: PillScene) -> [PillBeat] {
        [PillBeat(scene: card.leaving, curve: Exit.gentle.unInking),
         PillBeat(delay: Self.closingTime, scene: PillScene(state: .processing, stage: .leaving), curve: Self.closing),
         PillBeat(delay: Self.closedTime, scene: nil, curve: Exit.hurried.dematerializing)]
    }

    private func changing(_ scene: PillScene, to state: PillState) -> [PillBeat] {
        guard !Self.crossesWords(from: scene, to: state) else { return clearing(scene, thenForming: state) }
        let swaps = scene.state.isListening && state.isListening
        return [PillBeat(scene: PillScene(state: state), curve: swaps ? Self.swapping : Self.morphing)]
    }

    private func clearing(_ scene: PillScene, thenForming state: PillState) -> [PillBeat] {
        let clearing = PillBeat(scene: scene.leaving, curve: Exit.gentle.unInking)
        return [clearing] + forming(state, on: Self.morphing).map { $0.delayed(by: Exit.gentle.clearsIn) }
    }

    private func forming(_ state: PillState, on curve: PillCurve) -> [PillBeat] {
        [PillBeat(scene: PillScene(state: state, stage: .forming), curve: curve),
         PillBeat(delay: Self.formingTime, scene: PillScene(state: state), curve: Self.inking)]
    }

    private func leaving(_ scene: PillScene?, _ exit: Exit) -> [PillBeat] {
        guard let scene else { return [] }
        guard !reducesMotion else { return [PillBeat(scene: nil, curve: Self.crossfade)] }
        guard scene.stage != .budding else { return [PillBeat(scene: nil, curve: exit.dematerializing)] }
        guard !scene.state.isAnswer else { return closing(scene) }
        return [PillBeat(scene: scene.leaving, curve: exit.unInking),
                PillBeat(delay: exit.clearsIn, scene: nil, curve: exit.dematerializing)]
    }
}

private extension PillBeat {
    func delayed(by time: TimeInterval) -> PillBeat {
        PillBeat(delay: delay + time, scene: scene, curve: curve)
    }
}

enum PillMotionPreference {
    case system
    case full
    case reduced

    var reducesMotion: Bool {
        switch self {
        case .system: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        case .full: false
        case .reduced: true
        }
    }
}
