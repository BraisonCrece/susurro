import AppKit
import ApplicationServices

/// Reads the text immediately before the caret in the focused UI element, through the
/// Accessibility API (Susurro already holds the AX grant for the hotkey and ⌘V). It lets
/// the refiner continue an existing sentence naturally and the injector decide the leading
/// space exactly. Not every app exposes its text over AX (some Electron apps, web views) —
/// callers must treat nil as "unknown".
struct FocusContext {
    let field: FieldKind
    let textBeforeCaret: String?

    static let unreadable = FocusContext(field: .unknown, textBeforeCaret: nil)

    static func read(includingText: Bool, maxLength: Int = 200) -> FocusContext {
        guard let focused = focusedElement() else { return .unreadable }
        let subrole = focused.stringValue(of: kAXSubroleAttribute)
        let field = FieldKind(role: focused.stringValue(of: kAXRoleAttribute), subrole: subrole)

        // Never read (nor ship to the cloud) password fields. Secure fields are regular
        // AXTextFields with the AXSecureTextField SUBrole, so that is the attribute to
        // check (macOS already refuses to expose their content, this is defense in depth).
        let isPassword = subrole == NSAccessibility.Subrole.secureTextField.rawValue
        let text = includingText && !isPassword ? textBeforeCaret(in: focused, maxLength: maxLength) : nil
        return FocusContext(field: field, textBeforeCaret: text)
    }

    private static func focusedElement() -> AXUIElement? {
        var focusedRef: CFTypeRef?
        let systemWide = AXUIElementCreateSystemWide()
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString,
                                            &focusedRef) == .success,
              let focusedRef, CFGetTypeID(focusedRef) == AXUIElementGetTypeID()
        else { return nil }
        return focusedRef as! AXUIElement
    }

    private static func textBeforeCaret(in focused: AXUIElement, maxLength: Int) -> String? {
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString,
                                            &rangeRef) == .success,
              let rangeRef, CFGetTypeID(rangeRef) == AXValueGetTypeID()
        else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(rangeRef as! AXValue, .cfRange, &selection) else { return nil }

        // A caret at position 0 is a real answer: there is nothing before the cursor.
        guard selection.location > 0 else { return "" }

        let start = max(0, selection.location - maxLength)
        var query = CFRange(location: start, length: selection.location - start)
        guard let queryValue = AXValueCreate(.cfRange, &query) else { return nil }

        var textRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
                  focused, kAXStringForRangeParameterizedAttribute as CFString,
                  queryValue, &textRef) == .success,
              let text = textRef as? String
        else { return nil }
        return text
    }
}

enum FieldKind: Equatable {
    case singleLine
    case multiLine
    case unknown

    private typealias Role = NSAccessibility.Role
    private typealias Subrole = NSAccessibility.Subrole

    init(role: String?, subrole: String?) {
        switch (role, subrole) {
        case (_, Subrole.searchField.rawValue), (Role.textField.rawValue, _), (Role.comboBox.rawValue, _):
            self = .singleLine
        case (Role.textArea.rawValue, _):
            self = .multiLine
        default:
            self = .unknown
        }
    }
}

private extension AXUIElement {
    func stringValue(of attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}
