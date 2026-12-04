import AppKit

/// The answer's text: read-only and selectable, so ⌘C, ⌘A and dragging a selection across
/// paragraphs work as in any Mac app.
final class AnswerTextView: NSTextView {
    enum Copy: Equatable {
        case selection, everything, nothing
    }

    var onCopyAll: () -> Void = {}

    /// TextKit 1, the same layout `AnswerMarkdown.size(of:width:)` measures the card with.
    static func make() -> AnswerTextView {
        let view = AnswerTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        return view
    }

    /// With nothing selected ⌘C copies the whole answer, so its menu item must stay enabled.
    static func copying(_ selection: NSRange, of length: Int) -> Copy {
        if selection.length > 0 { return .selection }
        return length > 0 ? .everything : .nothing
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard item.action == #selector(copy(_:)) else { return super.validateUserInterfaceItem(item) }
        return Self.copying(selectedRange(), of: textStorage?.length ?? 0) != .nothing
    }

    override func copy(_ sender: Any?) {
        switch Self.copying(selectedRange(), of: textStorage?.length ?? 0) {
        case .selection: super.copy(sender)
        case .everything: onCopyAll()
        case .nothing: break
        }
    }
}

enum AnswerScroll {
    struct Fades: Equatable {
        var top: CGFloat
        var bottom: CGFloat
    }

    private static let topFade: CGFloat = 16
    private static let bottomFade: CGFloat = 24
    private static let slack: CGFloat = 1

    static func fades(offset: CGFloat, visible: CGFloat, content: CGFloat) -> Fades {
        Fades(top: offset > slack ? topFade : 0, bottom: offset + visible < content - slack ? bottomFade : 0)
    }

    static func overflows(visible: CGFloat, content: CGFloat) -> Bool {
        content - visible > slack
    }

    /// While the reader is at the tail, the text that streams in keeps scrolling into view.
    static func isAtTail(offset: CGFloat, visible: CGFloat, content: CGFloat) -> Bool {
        offset + visible >= content - slack
    }
}
