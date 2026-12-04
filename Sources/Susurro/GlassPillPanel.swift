import AppKit

final class GlassPillPanel: NSPanel {
    private static let escapeKeyCode: UInt16 = 53

    /// Only the answer card takes clicks, and the keyboard once its text is clicked: a
    /// click on a button leaves the app in front with the keyboard, and the panel never
    /// activates Susurro.
    var showsCard = false {
        didSet { ignoresMouseEvents = !showsCard }
    }
    var onClose: () -> Void = {}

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
        becomesKeyOnlyIfNeeded = true
        autorecalculatesKeyViewLoop = true
        isOpaque = false
        backgroundColor = .clear
        alphaValue = 1
        hasShadow = false
    }

    override var canBecomeKey: Bool { showsCard }
    override var canBecomeMain: Bool { false }

    /// Esc closes the card wherever its focus sits: the text view alone hears it only as the
    /// first responder. Keys typed while a card closes are dropped instead of beeping.
    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown else { return super.sendEvent(event) }
        guard showsCard else { return }
        guard event.keyCode == Self.escapeKeyCode else { return super.sendEvent(event) }
        onClose()
    }

    /// ⌘W closes the card, as it closes any Mac window.
    override func performClose(_ sender: Any?) {
        if showsCard { onClose() }
    }

    func place(on screen: NSScreen?) {
        guard let screen else { return }
        setFrameOrigin(PillLayout.panelOrigin(onScreenWithVisibleFrame: screen.visibleFrame))
    }
}

extension NSScreen {
    static var underTheMouse: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? main ?? screens.first
    }
}

struct PanelVisibility: CustomStringConvertible {
    let windowAlpha: CGFloat
    let showsGlass: Bool
    let isOrderedIn: Bool
    let isOnActiveSpace: Bool
    let isUnoccluded: Bool
    let frame: NSRect
    let screenFrames: [NSRect]
    let activationPolicy: NSApplication.ActivationPolicy

    @MainActor
    init(of panel: NSPanel, showingGlass: Bool) {
        windowAlpha = panel.alphaValue
        showsGlass = showingGlass
        isOrderedIn = panel.isVisible
        isOnActiveSpace = panel.isOnActiveSpace
        isUnoccluded = panel.occlusionState.contains(.visible)
        frame = panel.frame
        screenFrames = NSScreen.screens.map(\.frame)
        activationPolicy = NSApp.activationPolicy()
    }

    var isEffective: Bool {
        windowAlpha > 0.99 && showsGlass && isOrderedIn && isOnActiveSpace && isUnoccluded && isOnAScreen
    }

    var isStrandedOffTheActiveSpace: Bool {
        isOrderedIn && !isOnActiveSpace
    }

    private var isOnAScreen: Bool {
        screenFrames.contains { $0.intersects(frame) }
    }

    var description: String {
        "windowAlpha=\(windowAlpha) glass=\(showsGlass) orderedIn=\(isOrderedIn) "
            + "activeSpace=\(isOnActiveSpace) unoccluded=\(isUnoccluded) frame=\(frame) "
            + "screens=\(screenFrames) policy=\(activationPolicy.rawValue)"
    }
}
