import AppKit
import ApplicationServices
import CoreGraphics

struct CommandSelection: Equatable {
    enum Format: Equatable {
        case plainText
        case html
        case slackQuill
    }

    let text: String
    let format: Format
    /// Unknown places are read-only: a guess must never paste over text.
    var site = SelectionSite.readOnly
}

enum SelectionResult: Equatable {
    case selected(CommandSelection)
    case none
    case forbidden
    case tooLong(limit: Int)

    func placed(at site: SelectionSite) -> SelectionResult {
        guard case .selected(var selection) = self else { return self }
        selection.site = site
        return .selected(selection)
    }
}

enum SelectionReader {
    private static let modifierMask: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]

    static func validate(_ text: String?,
                         format: CommandSelection.Format = .plainText,
                         maxCharacters: Int?) -> SelectionResult {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .none
        }
        if let limit = maxCharacters, limit > 0, text.count > limit {
            return .tooLong(limit: limit)
        }
        return .selected(CommandSelection(text: text, format: format))
    }

    static func readDirect(maxCharacters: Int?) -> SelectionResult {
        guard let focused = focusedElement() else { return .none }
        if isSecureField(focused) { return .forbidden }
        return validate(selectedText(in: focused), format: .plainText, maxCharacters: maxCharacters)
            .placed(at: site(of: focused))
    }

    static func isFocusedSecureField() -> Bool {
        guard let focused = focusedElement() else { return false }
        return isSecureField(focused)
    }

    @MainActor
    static func readViaClipboard(maxCharacters: Int?, timeout: TimeInterval = 0.2) async -> SelectionResult {
        if isFocusedSecureField() { return .forbidden }
        guard AXIsProcessTrusted() else { return .none }
        // Read before the ⌘C, from the element that holds the selection.
        let site = focusedElement().map(site(of:)) ?? .readOnly
        return await captureViaClipboard(on: .general, maxCharacters: maxCharacters,
                                         timeout: timeout,
                                         modifiersHeld: { physicalModifiersHeld },
                                         triggerCopy: postCopy)
            .placed(at: site)
    }

    @MainActor
    static func captureViaClipboard(on pasteboard: NSPasteboard,
                                    maxCharacters: Int?,
                                    timeout: TimeInterval = 0.2,
                                    modifierWaitTimeout: TimeInterval = 0.35,
                                    pollInterval: TimeInterval = 0.01,
                                    modifiersHeld: () -> Bool = { false },
                                    triggerCopy: () -> Void) async -> SelectionResult {
        let modifierDeadline = Date().addingTimeInterval(modifierWaitTimeout)
        while modifiersHeld(), Date() < modifierDeadline {
            try? await Task.sleep(for: .milliseconds(Int(pollInterval * 1000)))
        }

        let saved = pasteboard.snapshot
        let before = pasteboard.changeCount
        triggerCopy()

        let deadline = Date().addingTimeInterval(timeout)
        while pasteboard.changeCount == before, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(Int(pollInterval * 1000)))
        }

        guard pasteboard.changeCount != before else { return .none }
        let plain = pasteboard.string(forType: .string)
        let html = pasteboard.string(forType: .html)
        let customData = pasteboard.data(forType: RichTextBridge.webCustomDataType)
        let afterCopy = pasteboard.changeCount
        if pasteboard.changeCount == afterCopy {
            pasteboard.restore(saved)
        }
        if let customData,
           let entries = RichTextBridge.decodeWebCustomData(customData),
           let texty = entries[RichTextBridge.slackTextyKey],
           let markdown = RichTextBridge.quillDeltaToMarkdown(texty) {
            return validate(markdown, format: .slackQuill, maxCharacters: maxCharacters)
        }
        if let html, let markdown = RichTextBridge.htmlToMarkdown(html) {
            return validate(markdown, format: .html, maxCharacters: maxCharacters)
        }
        return validate(plain, format: .plainText, maxCharacters: maxCharacters)
    }

    private static var physicalModifiersHeld: Bool {
        !CGEventSource.flagsState(.hidSystemState).intersection(modifierMask).isEmpty
    }

    private static func focusedElement() -> AXUIElement? {
        var focusedRef: CFTypeRef?
        let systemWide = AXUIElementCreateSystemWide()
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString,
                                            &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID()
        else { return nil }
        return (focusedRef as! AXUIElement)
    }

    private static func isSecureField(_ element: AXUIElement) -> Bool {
        string(kAXSubroleAttribute, of: element) == NSAccessibility.Subrole.secureTextField.rawValue
    }

    private static func site(of element: AXUIElement) -> SelectionSite {
        var settable = DarwinBoolean(false)
        let valueIsSettable = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success
            && settable.boolValue
        return SelectionSite(role: string(kAXRoleAttribute, of: element), subrole: string(kAXSubroleAttribute, of: element),
                             valueIsSettable: valueIsSettable)
    }

    private static func string(_ attribute: String, of element: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func selectedText(in element: AXUIElement) -> String? {
        string(kAXSelectedTextAttribute, of: element)
    }

    private static func postCopy() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let cKey: CGKeyCode = 0x08
        let location: CGEventTapLocation = .cgAnnotatedSessionEventTap

        let down = CGEvent(keyboardEventSource: source, virtualKey: cKey, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: source, virtualKey: cKey, keyDown: false)
        up?.flags = .maskCommand

        down?.post(tap: location)
        up?.post(tap: location)
    }
}
