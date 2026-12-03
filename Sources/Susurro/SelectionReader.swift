import AppKit
import ApplicationServices
import CoreGraphics

enum SelectionResult: Equatable {
    case selected(String)
    case none
    case forbidden
    case tooLong(limit: Int)
}

enum SelectionReader {
    static func validate(_ text: String?, maxCharacters: Int?) -> SelectionResult {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .none
        }
        if let limit = maxCharacters, limit > 0, text.count > limit {
            return .tooLong(limit: limit)
        }
        return .selected(text)
    }

    static func readDirect(maxCharacters: Int?) -> SelectionResult {
        guard let focused = focusedElement() else { return .none }
        if isSecureField(focused) { return .forbidden }
        return validate(selectedText(in: focused), maxCharacters: maxCharacters)
    }

    static func isFocusedSecureField() -> Bool {
        guard let focused = focusedElement() else { return false }
        return isSecureField(focused)
    }

    @MainActor
    static func readViaClipboard(maxCharacters: Int?, timeout: TimeInterval = 0.15) async -> SelectionResult {
        if isFocusedSecureField() { return .forbidden }
        guard AXIsProcessTrusted() else { return .none }
        return await captureViaClipboard(on: .general, maxCharacters: maxCharacters,
                                         timeout: timeout, triggerCopy: postCopy)
    }

    @MainActor
    static func captureViaClipboard(on pasteboard: NSPasteboard,
                                    maxCharacters: Int?,
                                    timeout: TimeInterval = 0.15,
                                    pollInterval: TimeInterval = 0.01,
                                    triggerCopy: () -> Void) async -> SelectionResult {
        let saved = pasteboard.snapshot
        let before = pasteboard.changeCount
        triggerCopy()

        let deadline = Date().addingTimeInterval(timeout)
        while pasteboard.changeCount == before, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(Int(pollInterval * 1000)))
        }

        guard pasteboard.changeCount != before else { return .none }
        let copied = pasteboard.string(forType: .string)
        let afterCopy = pasteboard.changeCount
        if pasteboard.changeCount == afterCopy {
            pasteboard.restore(saved)
        }
        return validate(copied, maxCharacters: maxCharacters)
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
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &ref) == .success,
              let subrole = ref as? String
        else { return false }
        return subrole == NSAccessibility.Subrole.secureTextField.rawValue
    }

    private static func selectedText(in element: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &ref) == .success
        else { return nil }
        return ref as? String
    }

    private static func postCopy() {
        let source = CGEventSource(stateID: .privateState)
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
