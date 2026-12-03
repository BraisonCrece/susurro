import AppKit
import SwiftUI

enum PillState: Equatable {
    case holding
    case handsFree
    case processing
    case failed(String)
}

enum GlassLook {
    case followsWindow
    case forcedActive
}

final class GlassPill {
    let panel: GlassPillPanel
    private let display = PillDisplay()
    private let level = PillLevel()
    private var pendingDismissal: DispatchWorkItem?

    init(look: GlassLook = .followsWindow) {
        panel = GlassPillPanel(look: look)
        let host = NSHostingView(rootView: GlassPillView(display: display, level: level, look: look))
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
        dismiss(with: PillMotion.disappearing)
    }

    func cancel() {
        level.silence()
        let dismissal = DispatchWorkItem { [weak self] in self?.dismiss(with: PillMotion.cancelling) }
        pendingDismissal = dismissal
        DispatchQueue.main.asyncAfter(deadline: .now() + PillMotion.flattening, execute: dismissal)
    }

    private func show(_ state: PillState) {
        pendingDismissal?.cancel()
        panel.orderFrontRegardless()
        withAnimation(PillMotion.between(display.state, state)) { display.state = state }
    }

    private func dismiss(with animation: Animation) {
        withAnimation(animation) {
            display.state = nil
        } completion: { [weak self] in
            self?.orderOutIfStillHidden()
        }
    }

    private func orderOutIfStillHidden() {
        guard display.state == nil else { return }
        panel.orderOut(nil)
        level.reset()
    }
}

final class GlassPillPanel: NSPanel {
    private static let canvas = NSSize(width: 320, height: 96)
    private let look: GlassLook

    init(look: GlassLook) {
        self.look = look
        super.init(contentRect: NSRect(origin: .zero, size: Self.canvas),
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

    // Liquid Glass draws its inactive look in windows that are not key (Apple Developer Forums 818901).
    override var isKeyWindow: Bool { look == .forcedActive || super.isKeyWindow }
    override var isMainWindow: Bool { look == .forcedActive || super.isMainWindow }
}

@Observable
final class PillDisplay {
    var state: PillState?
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

    func loudness(at date: Date) -> CGFloat {
        let elapsed = lastFrame.map { max(0, date.timeIntervalSince($0)) } ?? .infinity
        lastFrame = date
        shown += (target - shown) * (1 - exp(-elapsed / Self.responseTime))
        return shown
    }

    private static func loudness(of rms: Float) -> CGFloat {
        let decibels = 20 * log10(max(rms, 1e-7))
        return CGFloat(min(1, max(0, (decibels + 52) / 32)))
    }
}

private enum PillMotion {
    static let flattening: TimeInterval = 0.08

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

private extension AnyTransition {
    static let pillContent = AnyTransition.opacity.combined(with: .scale(scale: 0.85))
}

struct GlassPillView: View {
    private static let widest: CGFloat = 300
    let display: PillDisplay
    let level: PillLevel
    let look: GlassLook
    @Namespace private var glass
    @Environment(\.appearsActive) private var windowAppearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassEffectContainer {
            if let state = display.state {
                PillFace(state: state, level: level)
                    .glassEffect(.regular, in: .capsule)
                    .glassEffectID("pill", in: glass)
                    .glassEffectTransition(reduceMotion ? .identity : .materialize)
            }
        }
        .frame(maxWidth: Self.widest)
        .environment(\.appearsActive, look == .forcedActive || windowAppearsActive)
    }
}

private struct PillFace: View {
    private static let swap = AnyTransition.pillContent.animation(.easeInOut(duration: 0.2))
    let state: PillState
    let level: PillLevel

    var body: some View {
        face.frame(width: width, height: height)
    }

    @ViewBuilder private var face: some View {
        switch state {
        case .holding, .handsFree:
            ListeningFace(level: level, isLocked: state == .handsFree).transition(Self.swap)
        case .processing:
            ProcessingDots().transition(Self.swap)
        case .failed(let reason):
            FailureFace(reason: reason).transition(Self.swap)
        }
    }

    private var width: CGFloat? {
        switch state {
        case .holding: 112
        case .handsFree: 136
        case .processing: 76
        case .failed: nil
        }
    }

    private var height: CGFloat {
        state == .processing ? 30 : 36
    }
}

private struct ListeningFace: View {
    let level: PillLevel
    let isLocked: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
            HStack(spacing: 10) {
                Circle()
                    .fill(.red)
                    .frame(width: 8, height: 8)
                    .opacity(reduceMotion ? 1 : Self.pulse(at: timeline.date))
                Waveform(loudness: level.loudness(at: timeline.date),
                         time: timeline.date.timeIntervalSinceReferenceDate,
                         sways: !reduceMotion)
                if isLocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .transition(.pillContent)
                }
            }
        }
    }

    private static func pulse(at date: Date) -> CGFloat {
        0.775 + 0.225 * cos(2 * .pi * date.timeIntervalSinceReferenceDate / 1.6)
    }
}

private struct Waveform: View {
    private static let restingShape: [CGFloat] = [0.6, 0.85, 1, 0.85, 0.6]
    private static let barWidth: CGFloat = 3
    private static let gap: CGFloat = 4
    private static let heights: ClosedRange<CGFloat> = 6...22
    let loudness: CGFloat
    let time: TimeInterval
    let sways: Bool

    var body: some View {
        Canvas { context, size in
            for bar in Self.restingShape.indices {
                context.fill(Capsule().path(in: rect(for: bar, in: size)), with: .style(.primary))
            }
        }
        .frame(width: Self.width, height: Self.heights.upperBound)
    }

    private static var width: CGFloat {
        CGFloat(restingShape.count) * barWidth + CGFloat(restingShape.count - 1) * gap
    }

    private func rect(for bar: Int, in size: CGSize) -> CGRect {
        let reach = Self.heights.upperBound - Self.heights.lowerBound
        let height = Self.heights.lowerBound + reach * loudness * shape(of: bar)
        return CGRect(x: CGFloat(bar) * (Self.barWidth + Self.gap), y: (size.height - height) / 2,
                      width: Self.barWidth, height: height)
    }

    private func shape(of bar: Int) -> CGFloat {
        guard sways else { return Self.restingShape[bar] }
        return 0.5 + 0.25 * (sin(time * 6 + Double(bar) * 0.7) + 1)
    }
}

private struct ProcessingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { dot in
                    let rise = Self.rise(of: dot, at: timeline.date)
                    Circle()
                        .frame(width: 5, height: 5)
                        .opacity(0.45 + 0.55 * rise)
                        .offset(y: reduceMotion ? 0 : -2 * rise)
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    private static func rise(of dot: Int, at date: Date) -> CGFloat {
        let time = date.timeIntervalSinceReferenceDate - Double(dot) * 0.16
        return max(0, sin(2 * .pi * time / 1.2))
    }
}

private struct FailureFace: View {
    let reason: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(reason)
                .lineLimit(1)
        }
        .font(.system(size: 13, weight: .medium))
        .padding(.horizontal, 14)
    }
}
