import AppKit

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
