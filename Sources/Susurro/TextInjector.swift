import AppKit
import ApplicationServices
import CoreGraphics

/// Pastes text into whatever app has focus by putting it on the clipboard and synthesizing
/// ⌘V. The clipboard is either borrowed for the paste or handed over to keep the text.
/// Pure mechanism: it pastes exactly what it is given — spacing policy lives upstream.
enum TextInjector {
    enum InjectionResult {
        case pasted
        /// The synthetic ⌘V was impossible (Accessibility grant missing, or silently
        /// invalidated by TCC); the text was left on the clipboard for a manual paste.
        case clipboardFallback
    }

    enum Clipboard {
        case borrowed
        case handedOver

        func carry(_ text: String, html: String? = nil,
                   customData: [(NSPasteboard.PasteboardType, Data)] = [],
                   on pasteboard: NSPasteboard, through paste: () -> Void) {
            switch self {
            case .borrowed:
                pasteboard.borrow(toPaste: text, html: html, customData: customData, through: paste)
            case .handedOver:
                pasteboard.handOver(text, html: html, customData: customData)
                paste()
            }
        }
    }

    static func inject(_ text: String, html: String? = nil,
                       customData: [(NSPasteboard.PasteboardType, Data)] = [],
                       clipboard: Clipboard = .borrowed) -> InjectionResult {
        guard !text.isEmpty else { return .pasted }
        let pasteboard = NSPasteboard.general

        guard AXIsProcessTrusted() else {
            // A deliberate hand-off for a manual ⌘V — a regular (non-transient) write,
            // so clipboard managers may legitimately keep it.
            pasteboard.handOver(text, html: html, customData: customData)
            return .clipboardFallback
        }

        clipboard.carry(text, html: html, customData: customData, on: pasteboard, through: paste)
        return .pasted
    }

    private static func paste() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let vKey: CGKeyCode = 0x09 // "v"
        let location: CGEventTapLocation = .cgAnnotatedSessionEventTap

        let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false)
        up?.flags = .maskCommand

        down?.post(tap: location)
        up?.post(tap: location)
    }
}

extension NSPasteboard {
    typealias Snapshot = [[PasteboardType: Data]]

    /// Marks personal data as concealed (nspasteboard.org) so clipboard managers neither
    /// record nor show it.
    static let concealedMarker: [(PasteboardType, Data)] = [(PasteboardType("org.nspasteboard.ConcealedType"), Data())]

    func borrow(toPaste text: String, html: String? = nil,
                customData: [(PasteboardType, Data)] = [],
                through paste: () -> Void) {
        let saved = snapshot
        holdTransient(text, html: html, customData: customData)
        let ourChange = changeCount
        paste()

        // Restore only after the focused app has had time to read the clipboard — and
        // only while it still holds our write: if the user copied something in the
        // meantime, their copy wins over the snapshot.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [self] in
            guard changeCount == ourChange else { return }
            restore(saved)
        }
    }

    func handOver(_ text: String, html: String? = nil, customData: [(PasteboardType, Data)] = []) {
        let item = NSPasteboardItem()
        for (type, data) in customData { item.setData(data, forType: type) }
        if let html { item.setString(html, forType: .html) }
        item.setString(text, forType: .string)
        clearContents()
        writeObjects([item])
    }

    /// The dictation passes through the clipboard only to ride the synthetic ⌘V; the
    /// transient marker (the de-facto standard from nspasteboard.org) tells clipboard
    /// managers not to record it in their history.
    func holdTransient(_ text: String, html: String? = nil, customData: [(PasteboardType, Data)] = []) {
        let item = NSPasteboardItem()
        for (type, data) in customData { item.setData(data, forType: type) }
        if let html { item.setString(html, forType: .html) }
        item.setString(text, forType: .string)
        item.setData(Data(), forType: PasteboardType("org.nspasteboard.TransientType"))
        clearContents()
        writeObjects([item])
    }

    var snapshot: Snapshot {
        (pasteboardItems ?? []).map { item in
            var contents: [PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { contents[type] = data }
            }
            return contents
        }
    }

    func restore(_ items: Snapshot) {
        clearContents()
        guard !items.isEmpty else { return }
        let restored = items.map { contents -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in contents { item.setData(data, forType: type) }
            return item
        }
        writeObjects(restored)
    }
}
