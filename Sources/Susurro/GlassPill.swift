import AppKit
import SwiftUI

enum PillState: Equatable {
    case holding
    case handsFree
    case processing
    case failed(String)

    var isListening: Bool { self == .holding || self == .handsFree }

    var isFailure: Bool {
        if case .failed = self { true } else { false }
    }
}

final class GlassPill {
    private static let orderOutDeadline: TimeInterval = 1
    let panel = GlassPillPanel()
    private let display = PillDisplay()
    private let level = PillLevel()
    private let motion: PillMotionPreference
    private var request = 0
    private var awaited: PillState?

    init(rhythm: PillRhythm = .live, motion: PillMotionPreference = .system) {
        self.motion = motion
        let host = NSHostingView(rootView: GlassPillView(display: display, level: level, rhythm: rhythm))
        host.sizingOptions = []
        panel.contentView = host
    }

    func showHolding() { show(.holding) }

    func showHandsFree() { show(.handsFree) }

    func showProcessing() { show(.processing) }

    func showError(_ reason: String) { show(.failed(reason)) }

    func update(level rms: Float) {
        DispatchQueue.main.async { [level] in level.hear(rms) }
    }

    func hide() {
        awaited = nil
        perform(choreography.hide(display.scene))
    }

    func cancel() {
        awaited = nil
        level.silence()
        perform(choreography.cancel(display.scene))
    }

    private func show(_ state: PillState) {
        guard !isDissolving else { return awaited = state }
        present(state)
    }

    private func present(_ state: PillState) {
        display.scale = panel.backingScaleFactor
        display.reducesMotion = motion.reducesMotion
        panel.orderFrontRegardless()
        perform(choreography.show(state, over: display.scene))
    }

    private var choreography: PillChoreography {
        PillChoreography(reducesMotion: display.reducesMotion)
    }

    private func perform(_ beats: [PillBeat]) {
        guard !beats.isEmpty else { return }
        request += 1
        let request = request
        for beat in beats {
            guard beat.delay > 0 else { play(beat, for: request); continue }
            after(beat.delay) { pill in pill.play(beat, for: request) }
        }
    }

    private func play(_ beat: PillBeat, for request: Int) {
        guard request == self.request else { return }
        guard let scene = beat.scene else { return dissolve(with: beat.curve, for: request) }
        if scene.state == .processing, display.scene?.state != .processing {
            display.waveStart = .now + beat.curve.duration
        }
        withAnimation(beat.curve.animation) { display.scene = scene }
    }

    private var isDissolving: Bool {
        display.scene == nil && panel.isVisible
    }

    private func dissolve(with curve: PillCurve, for request: Int) {
        withAnimation(curve.animation, completionCriteria: .removed) {
            display.scene = nil
        } completion: { [weak self] in
            self?.dissolved(for: request)
        }
        after(Self.orderOutDeadline) { pill in pill.dissolved(for: request) }
    }

    private func dissolved(for request: Int) {
        guard request == self.request, isDissolving else { return }
        level.reset()
        guard let state = awaited else { return panel.orderOut(nil) }
        awaited = nil
        present(state)
    }

    private func after(_ delay: TimeInterval, _ work: @escaping (GlassPill) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self.map(work) }
    }
}

final class GlassPillPanel: NSPanel {
    init() {
        super.init(contentRect: PillLayout.panel,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)
        isFloatingPanel = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        alphaValue = 1
        hasShadow = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@Observable
final class PillDisplay {
    var scene: PillScene?
    var scale: CGFloat = 2
    var reducesMotion = false
    var waveStart = Date.distantFuture
}

final class PillLevel {
    private static let responseTime: TimeInterval = 0.06
    private var target: CGFloat = 0
    private var shown: CGFloat = 0
    private var lastFrame: Date?

    func hear(_ rms: Float) {
        target = Self.loudness(of: rms)
    }

    func silence() {
        target = 0
    }

    func reset() {
        target = 0
        shown = 0
        lastFrame = nil
    }

    func loudness(at frame: Date) -> CGFloat {
        guard isNew(frame) else { return shown }
        shown += (target - shown) * progress(towards: frame)
        lastFrame = frame
        return shown
    }

    private func isNew(_ frame: Date) -> Bool {
        lastFrame.map { frame > $0 } ?? true
    }

    private func progress(towards frame: Date) -> CGFloat {
        guard let lastFrame else { return 1 }
        return 1 - exp(-frame.timeIntervalSince(lastFrame) / Self.responseTime)
    }

    private static func loudness(of rms: Float) -> CGFloat {
        let decibels = 20 * log10(max(rms, 1e-7))
        return CGFloat(min(1, max(0, (decibels + 52) / 32)))
    }
}

struct PillRhythm {
    static let live = PillRhythm(isFrozen: false)
    static let frozen = PillRhythm(isFrozen: true)
    private static let restingShape: [CGFloat] = [0.6, 0.85, 1, 0.85, 0.6]
    private static let pulsePeriod: TimeInterval = 1.6
    private static let wavePeriod: TimeInterval = 1.2
    private static let waveDelay: TimeInterval = 0.16
    let isFrozen: Bool

    func pulse(at date: Date) -> Double {
        isFrozen ? 1 : 0.875 + 0.125 * cos(2 * .pi * seconds(of: date) / Self.pulsePeriod)
    }

    func sway(ofBar bar: Int, at date: Date) -> CGFloat {
        isFrozen ? Self.restingShape[bar] : 0.75 + 0.25 * sin(seconds(of: date) * 6 + Double(bar) * 0.7)
    }

    func lift(ofDot dot: Int, at date: Date, since start: Date) -> CGFloat {
        let delayed = date.timeIntervalSince(start) - Double(dot) * Self.waveDelay
        return isFrozen || delayed < 0 ? 0 : max(0, sin(2 * .pi * delayed / Self.wavePeriod))
    }

    private func seconds(of date: Date) -> TimeInterval {
        date.timeIntervalSinceReferenceDate
    }
}

extension PillCurve {
    var animation: Animation {
        switch self {
        case .spring(let duration, let bounce): .spring(duration: duration, bounce: bounce)
        case .easeOut(let duration): .easeOut(duration: duration)
        case .easeInOut(let duration): .easeInOut(duration: duration)
        }
    }
}
