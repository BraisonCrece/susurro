import AppKit
import SwiftUI

enum PillState: Equatable {
    case holding
    case handsFree
    case processing
    case failed(String)
}

final class GlassPill {
    let panel = GlassPillPanel()
    private let display = PillDisplay()
    private let level = PillLevel()
    private var request = 0

    init(rhythm: PillRhythm = .live) {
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
        request += 1
        depart(with: PillMotion.disappearing, for: request)
    }

    func cancel() {
        request += 1
        let cancelling = request
        level.silence()
        withAnimation(PillMotion.flattening) { display.isFlattened = true }
        after(PillMotion.flatteningTime) { pill in pill.depart(with: PillMotion.cancelling, for: cancelling) }
    }

    private func show(_ state: PillState) {
        request += 1
        panel.orderFrontRegardless()
        withAnimation(PillMotion.between(display.state, state)) {
            display.isFlattened = false
            display.state = state
        }
    }

    private func depart(with animation: Animation, for request: Int) {
        guard request == self.request else { return }
        withAnimation(animation, completionCriteria: .removed) {
            display.state = nil
        } completion: { [weak self] in
            self?.orderOut(for: request)
        }
        after(PillMotion.orderOutDeadline) { pill in pill.orderOut(for: request) }
    }

    private func orderOut(for request: Int) {
        guard request == self.request else { return }
        panel.orderOut(nil)
        level.reset()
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
    var state: PillState?
    var isFlattened = false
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

    func lift(ofDot dot: Int, at date: Date) -> CGFloat {
        let delayed = seconds(of: date) - Double(dot) * Self.waveDelay
        return isFrozen ? 0 : max(0, sin(2 * .pi * delayed / Self.wavePeriod))
    }

    private func seconds(of date: Date) -> TimeInterval {
        date.timeIntervalSinceReferenceDate
    }
}

private enum PillMotion {
    static let flatteningTime: TimeInterval = 0.12
    static let orderOutDeadline: TimeInterval = 1

    static var flattening: Animation { .easeOut(duration: flatteningTime) }

    static var disappearing: Animation { reduced ?? .spring(duration: 0.30, bounce: 0) }

    static var cancelling: Animation { reduced ?? .spring(duration: 0.22, bounce: 0) }

    static func between(_ old: PillState?, _ new: PillState) -> Animation {
        if let reduced { return reduced }
        switch (old, new) {
        case (nil, _): return .spring(duration: 0.35, bounce: 0)
        case (.holding?, .handsFree), (.handsFree?, .holding): return .spring(duration: 0.35, bounce: 0.15)
        default: return .spring(duration: 0.4, bounce: 0)
        }
    }

    private static var reduced: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeInOut(duration: 0.15) : nil
    }
}
