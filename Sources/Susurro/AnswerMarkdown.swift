import AppKit

/// The answer card's light Markdown: bold and lists. It renders line by line, and a line's
/// look depends only on the lines above it, so whatever has streamed in never changes as
/// more of the answer arrives.
enum AnswerMarkdown {
    static let font = NSFont.systemFont(ofSize: 14)
    static let boldFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
    static let ink = NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .black }
    /// The pill's ink shadow (black at 0.3, 0.75 pt soft, 0.5 pt down) in AppKit's terms. As
    /// in the mockup, black text on light glass goes without it: there it only smudges.
    static let inkShadow: NSShadow = {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(name: nil) {
            $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .black.withAlphaComponent(0.3) : .clear
        }
        shadow.shadowBlurRadius = 1.5
        shadow.shadowOffset = NSSize(width: 0, height: -0.5)
        return shadow
    }()

    private static let blockGap: CGFloat = 8
    private static let itemGap: CGFloat = 4
    private static let indent: CGFloat = 18
    /// Centers the glyphs in their 20-point line, as CSS's line-height does in the mockup.
    private static let baselineOffset = (PillLayout.cardLine - NSLayoutManager().defaultLineHeight(for: font)) / 2

    private struct Line {
        enum Kind: Equatable {
            case paragraph
            case item(marker: String, depth: Int)
        }

        let kind: Kind
        let text: String
    }

    /// The answer as the card shows it: the model's leading line breaks go.
    static func text(of markdown: String) -> String {
        String(markdown.drop(while: \.isNewline))
    }

    static func attributed(_ markdown: String) -> NSAttributedString {
        let rendered = NSMutableAttributedString()
        var previous: (line: Line, style: NSParagraphStyle)?
        var afterABlank = false
        for line in lines(of: markdown) {
            guard let line else {
                afterABlank = true
                continue
            }
            let style = style(of: line, spaced: spacing(before: line, after: previous?.line, acrossABlank: afterABlank))
            if let previous {
                rendered.append(NSAttributedString(string: "\n", attributes: attributes(previous.style)))
            }
            if case .item(let marker, _) = line.kind {
                rendered.append(NSAttributedString(string: marker + "\t", attributes: attributes(style)))
            }
            for (index, run) in line.text.components(separatedBy: "**").enumerated() where !run.isEmpty {
                // An unclosed ** stays bold to the end of its line, so streamed words never unbold.
                rendered.append(NSAttributedString(string: run, attributes: attributes(style, bold: !index.isMultiple(of: 2))))
            }
            previous = (line, style)
            afterABlank = false
        }
        return rendered
    }

    /// What ⌘C and the copy button write as plain text: paragraphs, bullets, no Markdown marks.
    static func plainText(_ markdown: String) -> String {
        sourceLines(of: markdown).map { line in
            let content = line.drop { $0 == " " || $0 == "\t" }
            let indent = line.prefix(line.count - content.count)
            let bulleted = ["- ", "* "].contains { content.hasPrefix($0) } ? "• " + content.dropFirst(2) : String(content)
            return (indent + bulleted).replacingOccurrences(of: "**", with: "")
        }
        .joined(separator: "\n")
    }

    /// The rich copy, so Slack and Mail keep the bold and the lists.
    static func html(_ markdown: String) -> String {
        RichTextBridge.markdownToHTML(text(of: markdown))
    }

    /// The answer laid out as the card's text view lays it out (TextKit 1).
    static func size(of markdown: String, width: CGFloat) -> CGSize {
        let text = attributed(markdown)
        guard text.length > 0 else { return .zero }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        return layout.usedRect(for: container).size
    }

    private static func sourceLines(of markdown: String) -> [Substring] {
        text(of: markdown)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
    }

    /// nil stands for a blank line, which only spaces the blocks around it.
    private static func lines(of markdown: String) -> [Line?] {
        sourceLines(of: markdown).map { raw in
            let content = raw.drop { $0 == " " || $0 == "\t" }
            guard !content.allSatisfy(\.isWhitespace) else { return nil }
            let depth = raw.count - content.count >= 2 ? 2 : 1
            if ["- ", "* ", "• "].contains(where: { content.hasPrefix($0) }) {
                return Line(kind: .item(marker: "•", depth: depth), text: String(content.dropFirst(2)))
            }
            let digits = content.prefix { ("0"..."9").contains($0) }
            if !digits.isEmpty, content.dropFirst(digits.count).hasPrefix(". ") {
                return Line(kind: .item(marker: digits + ".", depth: depth), text: String(content.dropFirst(digits.count + 2)))
            }
            return Line(kind: .paragraph, text: String(content))
        }
    }

    private static func spacing(before line: Line, after previous: Line?, acrossABlank: Bool) -> CGFloat {
        guard let previous else { return 0 }
        guard !acrossABlank else { return blockGap }
        switch (previous.kind, line.kind) {
        case (.item, .item): return itemGap
        case (.paragraph, .paragraph): return 0
        default: return blockGap
        }
    }

    private static func style(of line: Line, spaced spacing: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = PillLayout.cardLine
        style.maximumLineHeight = PillLayout.cardLine
        style.paragraphSpacingBefore = spacing
        if case .item(_, let depth) = line.kind {
            let textStart = indent * CGFloat(depth)
            style.tabStops = [NSTextTab(textAlignment: .left, location: textStart)]
            style.firstLineHeadIndent = textStart - indent
            style.headIndent = textStart
        }
        return style
    }

    private static func attributes(_ style: NSParagraphStyle, bold: Bool = false) -> [NSAttributedString.Key: Any] {
        [.font: bold ? boldFont : font, .foregroundColor: ink, .shadow: inkShadow,
         .paragraphStyle: style, .baselineOffset: baselineOffset]
    }
}
