import AppKit
import os

private struct PanelVisibility: CustomStringConvertible {
    let windowAlpha: CGFloat
    let contentOpacity: Float
    let isOrderedIn: Bool
    let isOnActiveSpace: Bool
    let isUnoccluded: Bool
    let frame: NSRect
    let screenFrames: [NSRect]
    let activationPolicy: NSApplication.ActivationPolicy

    init(of panel: NSPanel) {
        windowAlpha = panel.alphaValue
        contentOpacity = panel.contentView?.layer?.opacity ?? 0
        isOrderedIn = panel.isVisible
        isOnActiveSpace = panel.isOnActiveSpace
        isUnoccluded = panel.occlusionState.contains(.visible)
        frame = panel.frame
        screenFrames = NSScreen.screens.map(\.frame)
        activationPolicy = NSApp.activationPolicy()
    }

    var isEffective: Bool {
        isFullyOpaque && isOrderedIn && isOnActiveSpace && isUnoccluded && isOnAScreen
    }

    private var isFullyOpaque: Bool {
        windowAlpha > 0.99 && contentOpacity > 0.99
    }

    private var isOnAScreen: Bool {
        screenFrames.contains { $0.intersects(frame) }
    }

    var description: String {
        "windowAlpha=\(windowAlpha) contentOpacity=\(contentOpacity) orderedIn=\(isOrderedIn) "
            + "activeSpace=\(isOnActiveSpace) unoccluded=\(isUnoccluded) frame=\(frame) "
            + "screens=\(screenFrames) policy=\(activationPolicy.rawValue)"
    }
}

/// A floating, non-activating pill near the bottom of the screen that shows recording /
/// processing state with a live audio-reactive equalizer. It never becomes key and ignores
/// mouse events, so it never steals focus from the app receiving the dictated text.
final class RecordingOverlay {
    private final class Panel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private let panel: Panel
    private let content: NSVisualEffectView
    private let waveform: WaveformView
    private let dot: NSView
    private var timer: Timer?
    private var targetLevel: CGFloat = 0
    private var smoothedLevel: CGFloat = 0
    private var pulse: CGFloat = 0
    private var presence = PillPresence()
    private var environmentObservers: [NSObjectProtocol] = []
    private static let log = Logger(subsystem: "com.local.susurro", category: "overlay")
    private static let fadeOutDuration: CFTimeInterval = 0.18

    init() {
        let size = NSSize(width: 132, height: 40)
        panel = Panel(contentRect: NSRect(origin: .zero, size: size),
                      styleMask: [.borderless, .nonactivatingPanel],
                      backing: .buffered,
                      defer: false)
        panel.isFloatingPanel = true
        // .statusBar gets hidden together with the menu bar over fullscreen Spaces;
        // .screenSaver floats above fullscreen apps (the level HUDs like the volume
        // indicator use).
        panel.level = .screenSaver
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Never animated: a dropped window fade would leave the pill ordered in but invisible.
        panel.alphaValue = 1

        content = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        content.material = .hudWindow
        content.blendingMode = .behindWindow
        content.state = .active
        content.wantsLayer = true
        content.layer?.cornerRadius = size.height / 2
        content.layer?.masksToBounds = true
        content.layer?.opacity = 0
        content.autoresizingMask = [.width, .height]

        dot = NSView(frame: NSRect(x: 18, y: size.height / 2 - 5, width: 10, height: 10))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 5
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor

        waveform = WaveformView(frame: NSRect(x: 38, y: 0, width: size.width - 54, height: size.height))
        waveform.autoresizingMask = [.width, .height]

        content.addSubview(dot)
        content.addSubview(waveform)
        panel.contentView = content
        followDisplayEnvironment()
    }

    func showRecording() {
        waveform.mode = .recording
        targetLevel = 0
        smoothedLevel = 0
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        send(.show(.recording))
    }

    func showProcessing() {
        waveform.mode = .processing
        dot.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.6).cgColor
        send(.show(.processing))
    }

    func update(level rms: Float) {
        // Map RMS to a perceptual dB scale so normal-volume speech fills most of the range
        // instead of barely registering (loudness is logarithmic, not linear).
        let db = 20 * log10(max(rms, 1e-7))
        let floor: Float = -52
        let ceiling: Float = -20
        let normalized = max(0, min(1, (db - floor) / (ceiling - floor)))
        DispatchQueue.main.async { [weak self] in
            self?.targetLevel = CGFloat(normalized)
        }
    }

    func hide() {
        send(.hide)
    }

    private func send(_ event: PillPresence.Event) {
        switch presence.handle(event) {
        case .present: present()
        case .fadeOut(let token): fadeOut(token: token)
        case .orderOut: orderOut()
        case .nothing: break
        }
    }

    private func present() {
        positionPanel()
        panel.hasShadow = true
        panel.orderFrontRegardless()
        fadeContent(to: 1, over: 0.15) { [weak self] in self?.panel.invalidateShadow() }
        startTimer()
        auditVisibility()
    }

    private func fadeOut(token: Int) {
        panel.hasShadow = false
        let finish: () -> Void = { [weak self] in self?.send(.hideFinished(token: token)) }
        fadeContent(to: 0, over: Self.fadeOutDuration, then: finish)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.fadeOutDuration + 0.1, execute: finish)
    }

    private func orderOut() {
        panel.orderOut(nil)
        stopTimer()
    }

    private func fadeContent(to opacity: Float, over duration: CFTimeInterval,
                             then completion: @escaping () -> Void) {
        guard let layer = content.layer else { return completion() }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = (layer.presentation() ?? layer).opacity
        fade.toValue = opacity
        fade.duration = duration
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock(completion)
        layer.opacity = opacity
        layer.add(fade, forKey: "fade")
        CATransaction.commit()
    }

    private func auditVisibility() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.presence.isShown else { return }
            let visibility = PanelVisibility(of: self.panel)
            guard !visibility.isEffective else { return }
            Self.log.error("pill presented but not visible: \(visibility.description, privacy: .public)")
        }
    }

    private func followDisplayEnvironment() {
        let workspace = NSWorkspace.shared.notificationCenter
        let names = [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.activeSpaceDidChangeNotification]
        environmentObservers = names.map { name in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                self?.displayEnvironmentChanged(note.name.rawValue)
            }
        }
        environmentObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.displayEnvironmentChanged("screens \(NSScreen.screens.map(\.frame))")
        })
    }

    private func displayEnvironmentChanged(_ change: String) {
        Self.log.notice("display environment: \(change, privacy: .public)")
        send(.displayEnvironmentChanged)
    }

    private func positionPanel() {
        // NSScreen.main follows our own (nonexistent) key window, which on multi-display
        // setups means "the primary screen" — not where the user is typing. The screen
        // under the mouse is the best cheap proxy for where the dictation will land.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        // ~5 mm (14 pt) above the bottom of the usable area, so the Dock never covers it.
        panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 14))
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func step() {
        smoothedLevel += (targetLevel - smoothedLevel) * 0.35
        if waveform.mode == .processing {
            smoothedLevel += (0.45 - smoothedLevel) * 0.10
        }
        waveform.level = smoothedLevel
        waveform.advance()

        pulse += 0.12
        let alpha: CGFloat = waveform.mode == .recording ? (0.55 + 0.45 * (sin(pulse) + 1) / 2) : 0.6
        dot.layer?.opacity = Float(alpha)
    }
}

private final class WaveformView: NSView {
    var level: CGFloat = 0
    var mode: OverlayMode = .recording

    private let barCount = 5
    private let phases: [CGFloat]
    private var tick: CGFloat = 0

    override init(frame frameRect: NSRect) {
        phases = (0..<barCount).map { CGFloat($0) * 0.7 }
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func advance() {
        tick += 0.20
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let barWidth: CGFloat = 4
        let gap: CGFloat = 5
        let totalWidth = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * gap
        let startX = (bounds.width - totalWidth) / 2
        let midY = bounds.height / 2
        let maxBar = bounds.height * 0.72

        NSColor.white.setFill()
        for index in 0..<barCount {
            let wave = (sin(tick + phases[index]) + 1) / 2
            let amplitude: CGFloat
            switch mode {
            case .recording:
                amplitude = max(0.12, min(1, level)) * (0.5 + 0.5 * wave)
            case .processing:
                amplitude = 0.25 + 0.45 * wave
            }
            let height = max(barWidth, maxBar * amplitude)
            let x = startX + CGFloat(index) * (barWidth + gap)
            let rect = NSRect(x: x, y: midY - height / 2, width: barWidth, height: height)
            NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
        }
    }
}
