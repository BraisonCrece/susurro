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
    private static let buddingTime: TimeInterval = 0.09
    private static let formingTime: TimeInterval = 0.12

    let reducesMotion: Bool

    func show(_ state: PillState, over scene: PillScene?) -> [PillBeat] {
        guard let scene else { return appearing(state) }
        guard !reducesMotion else { return [crossfading(to: state)] }
        switch scene.stage {
        case .budding: return forming(state, on: Self.spreading)
        case .forming where !Self.crossesAnError(from: scene, to: state): return [PillBeat(scene: PillScene(state: state), curve: Self.inking)]
        case .forming, .shown, .leaving: return changing(scene, to: state)
        }
    }

    func hide(_ scene: PillScene?) -> [PillBeat] {
        leaving(scene, .gentle)
    }

    func cancel(_ scene: PillScene?) -> [PillBeat] {
        guard let flat = scene?.flattened, !reducesMotion, flat.stage != .budding else { return hide(scene) }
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

    private static func crossesAnError(from scene: PillScene, to state: PillState) -> Bool {
        scene.state.isFailure || state.isFailure
    }

    private func changing(_ scene: PillScene, to state: PillState) -> [PillBeat] {
        guard !Self.crossesAnError(from: scene, to: state) else { return clearing(scene, thenForming: state) }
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
