import AppKit
import Foundation

/// Bidirectional bridge between semantic HTML (from rich-text editors on NSPasteboard) and
/// clean Markdown (for the LLM to transform).
///
/// Design invariants:
/// - Pure, deterministic, no external dependencies.
/// - HTML → Markdown uses Foundation's DOM parser (`XMLDocument` with `.documentTidyHTML`),
///   never regexes over HTML.
/// - Returns `nil` when the HTML carries no semantic formatting (e.g. syntax-highlighted code
///   wrapped in `<span style="color:…">`), so callers fall back to plain text untouched.
/// - Markdown → HTML parses inline code spans before emphasis/links so characters inside
///   backticks are never mangled.
enum RichTextBridge {
    private static let semanticTags: Set<String> = [
        "ul", "ol", "li",
        "b", "strong", "i", "em", "s", "del", "strike",
        "code", "pre", "a", "blockquote",
        "h1", "h2", "h3", "h4", "h5", "h6",
    ]

    // MARK: - HTML → Markdown

    /// Converts HTML from the pasteboard into Markdown if it contains semantic formatting.
    /// Returns `nil` when the HTML has no semantic tags (plain text or styled spans only).
    static func htmlToMarkdown(_ html: String) -> String? {
        guard let body = parseHTMLBody(html) else { return nil }
        guard containsSemanticTag(body) else { return nil }

        var writer = MarkdownWriter()
        writer.renderChildren(of: body)
        let result = writer.finish()
        return result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : result
    }

    private static func parseHTMLBody(_ html: String) -> XMLElement? {
        let wrapped = ensuringUTF8Document(html)
        guard let doc = try? XMLDocument(xmlString: wrapped, options: [.documentTidyHTML]),
              let root = doc.rootElement()
        else { return nil }
        return findElement(named: "body", in: root) ?? root
    }

    /// `XMLDocument` with `.documentTidyHTML` uses HTML4 libtidy, which only honors the
    /// `http-equiv` charset declaration when decoding UTF-8 text.
    private static func ensuringUTF8Document(_ html: String) -> String {
        let meta = "<meta http-equiv=\"Content-Type\" content=\"text/html; charset=utf-8\">"
        let lower = html.lowercased()
        if lower.contains("<html") {
            if lower.contains("http-equiv") && lower.contains("charset") { return html }
            if let headRange = lower.range(of: "<head>") {
                var copy = html
                copy.insert(contentsOf: meta, at: headRange.upperBound)
                return copy
            }
            if let bodyRange = lower.range(of: "<body") {
                var copy = html
                copy.insert(contentsOf: "<head>\(meta)</head>", at: bodyRange.lowerBound)
                return copy
            }
        }
        return "<!DOCTYPE html><html><head>\(meta)</head><body>\(html)</body></html>"
    }

    private static func findElement(named name: String, in node: XMLNode) -> XMLElement? {
        if let element = node as? XMLElement, element.name?.lowercased() == name {
            return element
        }
        for child in node.children ?? [] {
            if let found = findElement(named: name, in: child) { return found }
        }
        return nil
    }

    private static func containsSemanticTag(_ node: XMLNode) -> Bool {
        if let element = node as? XMLElement,
           let name = element.name?.lowercased(),
           semanticTags.contains(name) {
            return true
        }
        for child in node.children ?? [] {
            if containsSemanticTag(child) { return true }
        }
        return false
    }

    private struct MarkdownWriter {
        enum ListKind {
            case unordered
            case ordered(nextIndex: Int)
        }

        private var output = ""
        private var listStack: [ListKind] = []
        private var inPreformatted = false

        mutating func renderChildren(of node: XMLNode) {
            for child in node.children ?? [] {
                render(child)
            }
        }

        mutating func render(_ node: XMLNode) {
            switch node.kind {
            case .text:
                guard let raw = node.stringValue, !raw.isEmpty else { return }
                if inPreformatted {
                    output.append(raw)
                } else {
                    let collapsed = collapseFlowWhitespace(raw)
                    if collapsed == " " && (output.isEmpty || output.hasSuffix("\n") || output.hasSuffix(" ")) {
                        return
                    }
                    output.append(collapsed)
                }

            case .element:
                guard let element = node as? XMLElement else { return }
                renderElement(element)

            default:
                break
            }
        }

        private mutating func renderElement(_ element: XMLElement) {
            let tag = element.name?.lowercased() ?? ""
            switch tag {
            case "script", "style", "head", "meta", "title":
                return

            case "br":
                output.append("\n")

            case "p", "div", "section", "article":
                let hadContent = !output.isEmpty
                if hadContent { ensureBlankLineIfNotInList() }
                let before = output.count
                renderChildren(of: element)
                if output.count > before {
                    ensureNewline()
                }

            case "h1", "h2", "h3", "h4", "h5", "h6":
                let level = Int(tag.dropFirst()) ?? 1
                if !output.isEmpty { ensureBlankLine() }
                let content = renderInlineToString(element).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !content.isEmpty else { return }
                output.append(String(repeating: "#", count: level) + " " + content + "\n\n")

            case "blockquote":
                if !output.isEmpty { ensureBlankLine() }
                var inner = MarkdownWriter()
                inner.renderChildren(of: element)
                let text = inner.finish()
                guard !text.isEmpty else { return }
                let quoted = text.split(separator: "\n", omittingEmptySubsequences: false)
                    .map { $0.isEmpty ? ">" : "> \($0)" }
                    .joined(separator: "\n")
                output.append(quoted + "\n\n")

            case "pre":
                if !output.isEmpty { ensureBlankLine() }
                var inner = MarkdownWriter()
                inner.inPreformatted = true
                inner.renderChildren(of: element)
                let code = inner.output.trimmingCharacters(in: .newlines)
                output.append("```\n\(code)\n```\n\n")

            case "code":
                if inPreformatted {
                    renderChildren(of: element)
                } else {
                    let text = element.stringValue ?? ""
                    guard !text.isEmpty else { return }
                    if text.contains("`") {
                        output.append("`` \(text) ``")
                    } else {
                        output.append("`\(text)`")
                    }
                }

            case "strong", "b":
                wrapInline(element, delimiter: "**")

            case "em", "i":
                wrapInline(element, delimiter: "*")

            case "s", "del", "strike":
                wrapInline(element, delimiter: "~~")

            case "a":
                let label = renderInlineToString(element).trimmingCharacters(in: .whitespacesAndNewlines)
                let href = element.attribute(forName: "href")?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if href.isEmpty {
                    output.append(label)
                } else if label.isEmpty || label == href {
                    output.append(href)
                } else {
                    output.append("[\(label)](\(href))")
                }

            case "ul":
                if listStack.isEmpty && !output.isEmpty { ensureBlankLine() }
                listStack.append(.unordered)
                renderChildren(of: element)
                listStack.removeLast()
                if listStack.isEmpty { ensureNewline() }

            case "ol":
                if listStack.isEmpty && !output.isEmpty { ensureBlankLine() }
                let start = element.attribute(forName: "start")?.stringValue.flatMap(Int.init) ?? 1
                listStack.append(.ordered(nextIndex: start))
                renderChildren(of: element)
                listStack.removeLast()
                if listStack.isEmpty { ensureNewline() }

            case "li":
                renderListItem(element)

            default:
                renderChildren(of: element)
            }
        }

        private mutating func renderListItem(_ element: XMLElement) {
            ensureNewlineIfNeeded()

            // Support both nested <ul>/<ol> depth and Slack's flat `data-stringify-indent` attribute.
            let stackDepth = max(0, listStack.count - 1)
            let attrDepth = element.attribute(forName: "data-stringify-indent")?.stringValue.flatMap(Int.init) ?? 0
            let depth = max(stackDepth, attrDepth)
            let indent = String(repeating: "  ", count: depth)

            let marker: String
            if let current = listStack.last {
                switch current {
                case .unordered:
                    marker = "- "
                case .ordered(let next):
                    marker = "\(next). "
                    listStack[listStack.count - 1] = .ordered(nextIndex: next + 1)
                }
            } else {
                marker = "- "
            }

            // Separate direct inline/text children from nested <ul>/<ol> lists.
            let children = element.children ?? []
            var inlineText = ""
            var nestedLists: [XMLElement] = []
            for child in children {
                if let childElement = child as? XMLElement,
                   let name = childElement.name?.lowercased(),
                   name == "ul" || name == "ol" {
                    nestedLists.append(childElement)
                } else {
                    var inlineWriter = MarkdownWriter()
                    inlineWriter.render(child)
                    inlineText.append(inlineWriter.output)
                }
            }

            let trimmedItem = inlineText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedItem.isEmpty || nestedLists.isEmpty {
                output.append("\(indent)\(marker)\(trimmedItem)\n")
            }
            for nested in nestedLists {
                renderElement(nested)
            }
        }

        private mutating func wrapInline(_ element: XMLElement, delimiter: String) {
            let inner = renderInlineToString(element)
            guard !inner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                output.append(inner)
                return
            }
            // Keep leading/trailing spaces outside the delimiters (`**word** ` not `**word **`).
            let leading = inner.prefix(while: { $0 == " " })
            let trailing = inner.reversed().prefix(while: { $0 == " " })
            let core = inner.dropFirst(leading.count).dropLast(trailing.count)
            output.append("\(leading)\(delimiter)\(core)\(delimiter)\(String(trailing))")
        }

        private func renderInlineToString(_ element: XMLElement) -> String {
            var sub = MarkdownWriter()
            sub.renderChildren(of: element)
            return sub.output
        }

        private mutating func ensureNewline() {
            if !output.isEmpty && !output.hasSuffix("\n") {
                output.append("\n")
            }
        }

        private mutating func ensureNewlineIfNeeded() {
            if !output.isEmpty && !output.hasSuffix("\n") {
                output.append("\n")
            }
        }

        private mutating func ensureBlankLine() {
            if output.isEmpty { return }
            if output.hasSuffix("\n\n") { return }
            if output.hasSuffix("\n") {
                output.append("\n")
            } else {
                output.append("\n\n")
            }
        }

        private mutating func ensureBlankLineIfNotInList() {
            if listStack.isEmpty {
                ensureBlankLine()
            } else {
                ensureNewline()
            }
        }

        private func collapseFlowWhitespace(_ text: String) -> String {
            var result = ""
            var lastWasSpace = false
            for scalar in text.unicodeScalars {
                if scalar == "\u{00A0}" {
                    // Preserve non-breaking spaces as normal spaces.
                    if !lastWasSpace {
                        result.append(" ")
                        lastWasSpace = true
                    }
                } else if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                    if !lastWasSpace {
                        result.append(" ")
                        lastWasSpace = true
                    }
                } else {
                    result.unicodeScalars.append(scalar)
                    lastWasSpace = false
                }
            }
            return result
        }

        func finish() -> String {
            var cleaned = output
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { line -> String in
                    var s = String(line)
                    while s.hasSuffix(" ") { s.removeLast() }
                    return s
                }
                .joined(separator: "\n")
            while cleaned.contains("\n\n\n") {
                cleaned = cleaned.replacingOccurrences(of: "\n\n\n", with: "\n\n")
            }
            return cleaned.trimmingCharacters(in: .newlines)
        }
    }

    // MARK: - Markdown → HTML

    /// Converts Markdown into clean semantic HTML suitable for `NSPasteboard.PasteboardType.html`.
    static func markdownToHTML(_ markdown: String) -> String {
        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        var html = ""
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                index += 1
                continue
            }

            // Fenced code block
            if trimmed.hasPrefix("```") {
                var codeLines: [String] = []
                index += 1
                while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[index])
                    index += 1
                }
                if index < lines.count { index += 1 }
                html.append("<pre><code>\(escapeHTML(codeLines.joined(separator: "\n")))</code></pre>")
                continue
            }

            // Heading (# .. ######)
            if let heading = parseHeading(trimmed) {
                html.append("<h\(heading.level)>\(renderInlineHTML(heading.text))</h\(heading.level)>")
                index += 1
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while index < lines.count {
                    let qTrimmed = lines[index].trimmingCharacters(in: .whitespaces)
                    guard qTrimmed.hasPrefix(">") else { break }
                    var content = String(qTrimmed.dropFirst())
                    if content.hasPrefix(" ") { content.removeFirst() }
                    quoteLines.append(content)
                    index += 1
                }
                html.append("<blockquote>\(markdownToHTML(quoteLines.joined(separator: "\n")))</blockquote>")
                continue
            }

            // Unordered or ordered list (with nesting)
            if parseListLine(line) != nil {
                let (listHTML, nextIndex) = parseListBlock(lines: lines, start: index)
                html.append(listHTML)
                index = nextIndex
                continue
            }

            // Paragraph (consecutive plain lines until blank line or block starter)
            var paraLines: [String] = []
            while index < lines.count {
                let current = lines[index]
                let currentTrimmed = current.trimmingCharacters(in: .whitespaces)
                if currentTrimmed.isEmpty
                    || currentTrimmed.hasPrefix("```")
                    || currentTrimmed.hasPrefix(">")
                    || parseHeading(currentTrimmed) != nil
                    || parseListLine(current) != nil {
                    break
                }
                paraLines.append(renderInlineHTML(current))
                index += 1
            }
            html.append("<p>\(paraLines.joined(separator: "<br>"))</p>")
        }

        return html
    }

    private struct HeadingMatch {
        let level: Int
        let text: String
    }

    private static func parseHeading(_ trimmedLine: String) -> HeadingMatch? {
        let hashes = trimmedLine.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count) else { return nil }
        let rest = trimmedLine.dropFirst(hashes.count)
        guard rest.first == " " else { return nil }
        return HeadingMatch(level: hashes.count, text: String(rest.dropFirst()).trimmingCharacters(in: .whitespaces))
    }

    private struct ListLine {
        enum Kind: Equatable { case unordered, ordered }
        let indent: Int
        let kind: Kind
        let content: String
    }

    private static func parseListLine(_ line: String) -> ListLine? {
        var indent = 0
        var i = line.startIndex
        while i < line.endIndex {
            if line[i] == " " { indent += 1 }
            else if line[i] == "\t" { indent += 2 }
            else { break }
            i = line.index(after: i)
        }
        let rest = line[i...]
        if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("• ") {
            return ListLine(indent: indent, kind: .unordered, content: String(rest.dropFirst(2)))
        }
        let digits = rest.prefix(while: { $0.isNumber })
        if !digits.isEmpty {
            let afterDigits = rest.dropFirst(digits.count)
            if afterDigits.hasPrefix(". ") {
                return ListLine(indent: indent, kind: .ordered, content: String(afterDigits.dropFirst(2)))
            }
        }
        return nil
    }

    private static func parseListBlock(lines: [String], start: Int) -> (String, Int) {
        guard let first = parseListLine(lines[start]) else { return ("", start) }
        return buildList(lines: lines, index: start, baseIndent: first.indent, kind: first.kind)
    }

    private static func buildList(lines: [String], index: Int, baseIndent: Int, kind: ListLine.Kind) -> (String, Int) {
        let tag = kind == .unordered ? "ul" : "ol"
        var html = "<\(tag)>"
        var i = index

        while i < lines.count {
            guard let item = parseListLine(lines[i]) else { break }
            if item.indent < baseIndent { break }
            if item.indent == baseIndent && item.kind != kind { break }

            if item.indent > baseIndent {
                // Defensive: indented more than expected without parent item
                let (nested, next) = buildList(lines: lines, index: i, baseIndent: item.indent, kind: item.kind)
                html.append(nested)
                i = next
                continue
            }

            html.append("<li>\(renderInlineHTML(item.content))")
            i += 1

            // Consume any nested lists belonging to this item
            while i < lines.count, let nextItem = parseListLine(lines[i]), nextItem.indent > baseIndent {
                let (nested, next) = buildList(lines: lines, index: i, baseIndent: nextItem.indent, kind: nextItem.kind)
                html.append(nested)
                i = next
            }
            html.append("</li>")
        }

        html.append("</\(tag)>")
        return (html, i)
    }

    // MARK: - Inline Markdown → HTML

    private static func renderInlineHTML(_ text: String) -> String {
        var result = ""
        var i = text.startIndex

        while i < text.endIndex {
            // 1. Inline code (`...` or ``...``)
            if text[i] == "`" {
                var ticks = 0
                var tickEnd = i
                while tickEnd < text.endIndex && text[tickEnd] == "`" {
                    ticks += 1
                    tickEnd = text.index(after: tickEnd)
                }
                let closing = String(repeating: "`", count: ticks)
                if let closeRange = text.range(of: closing, range: tickEnd..<text.endIndex) {
                    var content = String(text[tickEnd..<closeRange.lowerBound])
                    if ticks > 1 && content.hasPrefix(" ") && content.hasSuffix(" ") && content.count >= 2 {
                        content.removeFirst()
                        content.removeLast()
                    }
                    result.append("<code>\(escapeHTML(content))</code>")
                    i = closeRange.upperBound
                    continue
                }
            }

            // 2. Link [label](url)
            if text[i] == "[", let link = parseLink(in: text, from: i) {
                result.append("<a href=\"\(escapeHTML(link.url))\">\(renderInlineHTML(link.label))</a>")
                i = link.endIndex
                continue
            }

            // 3. Bold (**...**)
            if text[i...].hasPrefix("**"),
               let close = findClosingDelimiter("**", in: text, after: text.index(i, offsetBy: 2)) {
                let inner = String(text[text.index(i, offsetBy: 2)..<close.lowerBound])
                result.append("<strong>\(renderInlineHTML(inner))</strong>")
                i = close.upperBound
                continue
            }

            // 4. Strikethrough (~~...~~)
            if text[i...].hasPrefix("~~"),
               let close = findClosingDelimiter("~~", in: text, after: text.index(i, offsetBy: 2)) {
                let inner = String(text[text.index(i, offsetBy: 2)..<close.lowerBound])
                result.append("<del>\(renderInlineHTML(inner))</del>")
                i = close.upperBound
                continue
            }

            // 5. Italic (*...*) — only when not surrounded by spaces
            if text[i] == "*",
               let next = text.index(i, offsetBy: 1, limitedBy: text.endIndex),
               next < text.endIndex,
               text[next] != " ",
               text[next] != "*",
               let close = findClosingSingleAsterisk(in: text, after: next) {
                let inner = String(text[next..<close])
                result.append("<em>\(renderInlineHTML(inner))</em>")
                i = text.index(after: close)
                continue
            }

            // Literal character (HTML-escaped)
            result.append(escapeHTMLChar(text[i]))
            i = text.index(after: i)
        }

        return result
    }

    private struct LinkMatch {
        let label: String
        let url: String
        let endIndex: String.Index
    }

    private static func parseLink(in text: String, from start: String.Index) -> LinkMatch? {
        let afterOpen = text.index(after: start)
        guard let closeBracket = text[afterOpen...].firstIndex(of: "]") else { return nil }
        let afterBracket = text.index(after: closeBracket)
        guard afterBracket < text.endIndex, text[afterBracket] == "(" else { return nil }
        let urlStart = text.index(after: afterBracket)
        guard let closeParen = text[urlStart...].firstIndex(of: ")") else { return nil }

        let label = String(text[afterOpen..<closeBracket])
        let url = String(text[urlStart..<closeParen]).trimmingCharacters(in: .whitespaces)
        guard url.hasPrefix("http://") || url.hasPrefix("https://") || url.hasPrefix("mailto:") else {
            return nil
        }
        return LinkMatch(label: label, url: url, endIndex: text.index(after: closeParen))
    }

    private static func findClosingDelimiter(_ delimiter: String, in text: String, after start: String.Index) -> Range<String.Index>? {
        guard start < text.endIndex,
              let range = text.range(of: delimiter, range: start..<text.endIndex),
              range.lowerBound > start
        else { return nil }
        return range
    }

    private static func findClosingSingleAsterisk(in text: String, after start: String.Index) -> String.Index? {
        var i = start
        while i < text.endIndex {
            if text[i] == "*" {
                let prev = text.index(before: i)
                let next = text.index(after: i)
                let nextIsAsterisk = next < text.endIndex && text[next] == "*"
                if text[prev] != " " && !nextIsAsterisk {
                    return i
                }
            }
            i = text.index(after: i)
        }
        return nil
    }

    // MARK: - Chromium Web Custom Data (Pickle) & Slack Quill Delta

    static let webCustomDataType = NSPasteboard.PasteboardType("org.chromium.web-custom-data")
    static let slackTextyKey = "slack/texty"

    /// Decodes Chromium's `org.chromium.web-custom-data` Pickle format:
    /// `[uint32 payloadSize][uint32 entryCount]` followed by `entryCount` pairs of
    /// 4-byte-aligned UTF-16LE length-prefixed strings. Returns `nil` on malformed data.
    static func decodeWebCustomData(_ data: Data) -> [String: String]? {
        var offset = 0
        guard let payloadSize = readUInt32(data, offset: &offset),
              let count = readUInt32(data, offset: &offset),
              Int(payloadSize) <= data.count - 4,
              count <= 128
        else { return nil }

        var entries: [String: String] = [:]
        for _ in 0..<count {
            guard let key = readUTF16String(data, offset: &offset),
                  let value = readUTF16String(data, offset: &offset)
            else { return nil }
            entries[key] = value
        }
        return entries
    }

    /// Encodes key/value pairs into Chromium's `org.chromium.web-custom-data` Pickle format.
    static func encodeWebCustomData(_ entries: [(String, String)]) -> Data {
        var payload = Data()
        appendUInt32(UInt32(entries.count), to: &payload)
        for (key, value) in entries {
            appendUTF16String(key, to: &payload)
            appendUTF16String(value, to: &payload)
        }
        var packet = Data()
        appendUInt32(UInt32(payload.count), to: &packet)
        packet.append(payload)
        return packet
    }

    private static func readUInt32(_ data: Data, offset: inout Int) -> UInt32? {
        guard offset + 4 <= data.count else { return nil }
        var value: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &value) { dest in
            data.copyBytes(to: dest, from: offset..<(offset + 4))
        }
        offset += 4
        return UInt32(littleEndian: value)
    }

    private static func readUTF16String(_ data: Data, offset: inout Int) -> String? {
        guard let charCount = readUInt32(data, offset: &offset) else { return nil }
        let byteCount = Int(charCount) * 2
        guard byteCount >= 0, offset + byteCount <= data.count else { return nil }
        let slice = data.subdata(in: offset..<(offset + byteCount))
        offset += byteCount
        if offset % 4 != 0 { offset += 4 - (offset % 4) }
        return String(data: slice, encoding: .utf16LittleEndian)
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendUTF16String(_ string: String, to data: inout Data) {
        let utf16 = Array(string.utf16)
        appendUInt32(UInt32(utf16.count), to: &data)
        for codeUnit in utf16 {
            var le = codeUnit.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        let remainder = data.count % 4
        if remainder != 0 {
            data.append(contentsOf: repeatElement(UInt8(0), count: 4 - remainder))
        }
    }

    /// Converts a Slack `slack/texty` Quill Delta JSON string (`{"ops":[...]}`) into Markdown.
    /// Returns `nil` if the delta contains no formatting attributes (plain text only).
    static func quillDeltaToMarkdown(_ json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ops = root["ops"] as? [[String: Any]]
        else { return nil }

        struct Line {
            var text: String = ""
            var attributes: [String: Any] = [:]
        }

        var lines: [Line] = [Line()]
        var hasFormatting = false

        for op in ops {
            guard let insert = op["insert"] as? String else { continue }
            let attrs = op["attributes"] as? [String: Any] ?? [:]
            if !attrs.isEmpty { hasFormatting = true }

            let parts = insert.split(separator: "\n", omittingEmptySubsequences: false)
            for (idx, part) in parts.enumerated() {
                if !part.isEmpty {
                    lines[lines.count - 1].text.append(formatQuillInline(String(part), attributes: attrs))
                }
                if idx < parts.count - 1 {
                    lines[lines.count - 1].attributes = attrs
                    lines.append(Line())
                }
            }
        }

        // Drop trailing empty line created after the final "\n" terminator.
        if lines.count > 1, lines.last?.text.isEmpty == true, lines.last?.attributes.isEmpty == true {
            lines.removeLast()
        }

        guard hasFormatting else { return nil }

        var outputLines: [String] = []
        var orderedCounters: [Int: Int] = [:]
        var inCodeBlock = false

        for line in lines {
            let isCodeBlock = (line.attributes["code-block"] as? Bool) == true
            if isCodeBlock {
                if !inCodeBlock {
                    outputLines.append("```")
                    inCodeBlock = true
                }
                outputLines.append(line.text)
                orderedCounters.removeAll()
                continue
            } else if inCodeBlock {
                outputLines.append("```")
                inCodeBlock = false
            }

            let indent = (line.attributes["indent"] as? Int) ?? 0
            let prefix = String(repeating: "  ", count: max(0, indent))

            if let list = line.attributes["list"] as? String {
                if list == "bullet" {
                    orderedCounters.removeAll()
                    outputLines.append("\(prefix)- \(line.text)")
                } else if list == "ordered" {
                    let next = (orderedCounters[indent] ?? 0) + 1
                    orderedCounters[indent] = next
                    outputLines.append("\(prefix)\(next). \(line.text)")
                } else {
                    outputLines.append("\(prefix)- \(line.text)")
                }
            } else if (line.attributes["blockquote"] as? Bool) == true {
                orderedCounters.removeAll()
                outputLines.append(line.text.isEmpty ? ">" : "> \(line.text)")
            } else {
                orderedCounters.removeAll()
                outputLines.append(line.text)
            }
        }

        if inCodeBlock {
            outputLines.append("```")
        }

        let result = outputLines.joined(separator: "\n")
        return result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : result
    }

    private static func formatQuillInline(_ text: String, attributes: [String: Any]) -> String {
        var result = text
        if (attributes["code"] as? Bool) == true {
            return result.contains("`") ? "`` \(result) ``" : "`\(result)`"
        }
        if let link = attributes["link"] as? String, !link.isEmpty, link != result {
            result = "[\(result)](\(link))"
        }
        if (attributes["bold"] as? Bool) == true {
            result = wrapPreservingEdgeSpaces(result, delimiter: "**")
        }
        if (attributes["italic"] as? Bool) == true {
            result = wrapPreservingEdgeSpaces(result, delimiter: "*")
        }
        if (attributes["strike"] as? Bool) == true {
            result = wrapPreservingEdgeSpaces(result, delimiter: "~~")
        }
        return result
    }

    private static func wrapPreservingEdgeSpaces(_ text: String, delimiter: String) -> String {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        let leading = text.prefix(while: { $0 == " " })
        let trailing = text.reversed().prefix(while: { $0 == " " })
        let core = text.dropFirst(leading.count).dropLast(trailing.count)
        return "\(leading)\(delimiter)\(core)\(delimiter)\(String(trailing))"
    }

    /// Converts Markdown into a Slack `slack/texty` Quill Delta JSON string (`{"ops":[...]}`).
    static func markdownToQuillDelta(_ markdown: String) -> String {
        let lines = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        var ops: [[String: Any]] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code block
            if trimmed.hasPrefix("```") {
                index += 1
                while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    if !lines[index].isEmpty {
                        ops.append(["insert": lines[index]])
                    }
                    ops.append(["insert": "\n", "attributes": ["code-block": true]])
                    index += 1
                }
                if index < lines.count { index += 1 }
                continue
            }

            // List item (unordered or ordered, preserving indentation level)
            if let listItem = parseListLine(line) {
                ops.append(contentsOf: parseInlineQuillOps(listItem.content))
                var attrs: [String: Any] = ["list": listItem.kind == .unordered ? "bullet" : "ordered"]
                let indentLevel = listItem.indent / 2
                if indentLevel > 0 {
                    attrs["indent"] = indentLevel
                }
                ops.append(["insert": "\n", "attributes": attrs])
                index += 1
                continue
            }

            // Blockquote
            if trimmed.hasPrefix(">") {
                var content = String(trimmed.dropFirst())
                if content.hasPrefix(" ") { content.removeFirst() }
                ops.append(contentsOf: parseInlineQuillOps(content))
                ops.append(["insert": "\n", "attributes": ["blockquote": true]])
                index += 1
                continue
            }

            // Heading (Slack composer has no H1-H6; render as bold line)
            if let heading = parseHeading(trimmed) {
                ops.append(contentsOf: parseInlineQuillOps(heading.text, inherited: ["bold": true]))
                ops.append(["insert": "\n"])
                index += 1
                continue
            }

            // Plain line
            if !line.isEmpty {
                ops.append(contentsOf: parseInlineQuillOps(line))
            }
            if index < lines.count - 1 {
                ops.append(["insert": "\n"])
            }
            index += 1
        }

        let payload: [String: Any] = ["ops": ops]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else { return "{\"ops\":[]}" }
        return json
    }

    private static func parseInlineQuillOps(_ text: String, inherited: [String: Any] = [:]) -> [[String: Any]] {
        var ops: [[String: Any]] = []
        var buffer = ""
        var i = text.startIndex

        func flushBuffer() {
            guard !buffer.isEmpty else { return }
            if inherited.isEmpty {
                ops.append(["insert": buffer])
            } else {
                ops.append(["insert": buffer, "attributes": inherited])
            }
            buffer = ""
        }

        while i < text.endIndex {
            // 1. Inline code (`...` or ``...``)
            if text[i] == "`" {
                var ticks = 0
                var tickEnd = i
                while tickEnd < text.endIndex && text[tickEnd] == "`" {
                    ticks += 1
                    tickEnd = text.index(after: tickEnd)
                }
                let closing = String(repeating: "`", count: ticks)
                if let closeRange = text.range(of: closing, range: tickEnd..<text.endIndex) {
                    flushBuffer()
                    var content = String(text[tickEnd..<closeRange.lowerBound])
                    if ticks > 1 && content.hasPrefix(" ") && content.hasSuffix(" ") && content.count >= 2 {
                        content.removeFirst()
                        content.removeLast()
                    }
                    var attrs = inherited
                    attrs["code"] = true
                    ops.append(["insert": content, "attributes": attrs])
                    i = closeRange.upperBound
                    continue
                }
            }

            // 2. Link [label](url)
            if text[i] == "[", let link = parseLink(in: text, from: i) {
                flushBuffer()
                var attrs = inherited
                attrs["link"] = link.url
                ops.append(contentsOf: parseInlineQuillOps(link.label, inherited: attrs))
                i = link.endIndex
                continue
            }

            // 3. Bold (**...**)
            if text[i...].hasPrefix("**"),
               let close = findClosingDelimiter("**", in: text, after: text.index(i, offsetBy: 2)) {
                flushBuffer()
                let inner = String(text[text.index(i, offsetBy: 2)..<close.lowerBound])
                var attrs = inherited
                attrs["bold"] = true
                ops.append(contentsOf: parseInlineQuillOps(inner, inherited: attrs))
                i = close.upperBound
                continue
            }

            // 4. Strikethrough (~~...~~)
            if text[i...].hasPrefix("~~"),
               let close = findClosingDelimiter("~~", in: text, after: text.index(i, offsetBy: 2)) {
                flushBuffer()
                let inner = String(text[text.index(i, offsetBy: 2)..<close.lowerBound])
                var attrs = inherited
                attrs["strike"] = true
                ops.append(contentsOf: parseInlineQuillOps(inner, inherited: attrs))
                i = close.upperBound
                continue
            }

            // 5. Italic (*...*)
            if text[i] == "*",
               let next = text.index(i, offsetBy: 1, limitedBy: text.endIndex),
               next < text.endIndex,
               text[next] != " ",
               text[next] != "*",
               let close = findClosingSingleAsterisk(in: text, after: next) {
                flushBuffer()
                let inner = String(text[next..<close])
                var attrs = inherited
                attrs["italic"] = true
                ops.append(contentsOf: parseInlineQuillOps(inner, inherited: attrs))
                i = text.index(after: close)
                continue
            }

            buffer.append(text[i])
            i = text.index(after: i)
        }

        flushBuffer()
        return ops
    }

    private static func escapeHTML(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            out.append(escapeHTMLChar(ch))
        }
        return out
    }

    private static func escapeHTMLChar(_ ch: Character) -> String {
        switch ch {
        case "&": "&amp;"
        case "<": "&lt;"
        case ">": "&gt;"
        case "\"": "&quot;"
        default: String(ch)
        }
    }
}
