import AppKit
import SwiftUI

/// The settings window, laid out like a Mac settings window: one toolbar button per pane, the
/// pane's name as the window title, minimize and zoom dimmed, and a height that follows the
/// pane. It reopens where it was left, on the pane used last. AppActivation flips the app out
/// of accessory mode while it is open so the fields can take keyboard focus.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate, NSToolbarDelegate {
    private static let frameName = "Ajustes"

    private var window: NSWindow?
    private var model: SettingsModel?
    private var pendingShow: Task<Void, Never>?
    private var pendingSection: SettingsSection?
    private var registeredWithActivation = false

    /// Brings the open window forward, on `section` when given; false when it is closed.
    func bringToFront(on section: SettingsSection?) -> Bool {
        if let window {
            if let section { select(section) }
            pendingShow?.cancel()
            pendingShow = AppActivation.bringToFront(window)
            return true
        }
        if pendingShow != nil {
            if let section { pendingSection = section }
            return true
        }
        return false
    }

    func open(on section: SettingsSection?, config: Config, vault: Vault?,
              saveConfig: @escaping (Config) -> Void,
              saveVault: @escaping (Vault) throws -> Void,
              loadVault: @escaping () -> Vault?) {
        guard !bringToFront(on: section) else { return }
        pendingSection = section
        let transitioning = AppActivation.windowWillOpen()
        registeredWithActivation = true
        pendingShow = Task { @MainActor [weak self] in
            await AppActivation.waitUntilReady(transitioning: transitioning)
            guard !Task.isCancelled, let self, self.window == nil else { return }

            let targetSection = self.pendingSection ?? .lastViewed()
            self.pendingSection = nil
            let model = SettingsModel(config: config, vault: vault, section: targetSection,
                                      saveConfig: saveConfig, saveVault: saveVault, loadVault: loadVault)
            let window = self.makeWindow(for: model)
            if window.setFrameUsingName(Self.frameName) {
                window.layoutIfNeeded()
                self.fitToContent(window)
            } else {
                window.center()
            }
            window.setFrameAutosaveName(Self.frameName)
            await AppActivation.present(window)
        }
    }

    /// Saves what is still waiting for a pause in the typing, before the app quits.
    func flush() {
        window?.makeFirstResponder(nil)
        model?.flush()
    }

    /// Builds the window without showing it. The window takes the pane's height as the
    /// hosting controller reports it; panes taller than the screen allows scroll instead.
    func makeWindow(for model: SettingsModel, on screen: NSScreen? = NSScreen.main) -> NSWindow {
        let maxPaneHeight = min(740, (screen?.visibleFrame.height ?? 900) - 140)
        let content = NSHostingController(rootView: SettingsView(model: model, maxPaneHeight: maxPaneHeight))
        content.sizingOptions = [.preferredContentSize]

        let window = NSWindow(contentViewController: content)
        window.styleMask = [.titled, .closable]
        window.collectionBehavior = AppActivation.desktopWindowBehavior
        window.isReleasedWhenClosed = false
        window.delegate = self

        let toolbar = NSToolbar(identifier: "SusurroSettings")
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconAndLabel
        window.toolbar = toolbar
        window.toolbarStyle = .preference

        self.window = window
        self.model = model
        select(model.section)
        return window
    }

    /// A restored frame carries the height of the pane it was saved on; keep its top-left
    /// corner and take the height of the pane opening now.
    private func fitToContent(_ window: NSWindow) {
        guard let size = window.contentViewController?.preferredContentSize, size.height > 0 else { return }
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: false)
    }

    private func select(_ section: SettingsSection) {
        // Ends the edit in progress so a field that commits on Return keeps what was typed.
        window?.makeFirstResponder(nil)
        model?.section = section
        window?.title = section.title
        window?.toolbar?.selectedItemIdentifier = section.toolbarItem
        section.remember()
    }

    @objc private func selectSection(_ item: NSToolbarItem) {
        guard let section = SettingsSection(rawValue: item.itemIdentifier.rawValue) else { return }
        select(section)
    }

    func windowWillClose(_ notification: Notification) {
        pendingShow?.cancel()
        pendingShow = nil
        pendingSection = nil
        flush()
        model?.cancelBackgroundWork()
        window = nil
        model = nil
        if registeredWithActivation {
            registeredWithActivation = false
            AppActivation.windowDidClose()
        }
    }

    // MARK: - NSToolbarDelegate

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        SettingsSection.allCases.map(\.toolbarItem)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let section = SettingsSection(rawValue: identifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = section.title
        item.image = NSImage(systemSymbolName: section.symbol, accessibilityDescription: nil)
        item.target = self
        item.action = #selector(selectSection(_:))
        return item
    }
}

private extension SettingsSection {
    var toolbarItem: NSToolbarItem.Identifier { .init(rawValue) }
}
