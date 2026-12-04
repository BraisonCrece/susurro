import Foundation

/// Where the selected text lives: only an editable field can take a rewrite in place.
enum SelectionSite: Equatable {
    case editable
    case readOnly

    /// Editable only when the focused element is a text field whose value Accessibility can
    /// change. A message selected in Slack has focus on an AXGroup with no settable value,
    /// while Slack's composer is a settable AXTextArea.
    init(role: String?, subrole: String?, valueIsSettable: Bool) {
        self = FieldKind(role: role, subrole: subrole) != .unknown && valueIsSettable ? .editable : .readOnly
    }
}

/// Command Mode over a selection: the model either rewrites it in place or answers about it,
/// and says which on the first line of its reply.
enum SelectionReply {
    enum Mode: Equatable {
        /// The reply is pasted over the selection.
        case replace
        /// The reply is shown beside the selection, which stays untouched.
        case answer
    }

    enum Event: Equatable {
        /// Arrives once, before any text.
        case mode(Mode)
        case text(String)
    }

    /// Reads the marker off a reply that streams in chunks cut anywhere, then passes the text
    /// through. A reply without a valid marker is an answer that keeps its first line: a
    /// misread reply must never overwrite the user's text.
    struct Parser {
        let site: SelectionSite
        private var pending = ""
        private var decided = false

        init(site: SelectionSite) {
            self.site = site
        }

        mutating func feed(_ chunk: String) -> [Event] {
            guard !decided else { return chunk.isEmpty ? [] : [.text(chunk)] }
            pending += chunk
            return decide(atEnd: false)
        }

        /// Resolves a reply that ended before its first line did, such as a lone marker.
        mutating func finish() -> [Event] {
            decided ? [] : decide(atEnd: true)
        }

        private static let markers: [String: Mode] = [
            "REPLACE": .replace, "[REPLACE]": .replace,
            "ANSWER": .answer, "[ANSWER]": .answer,
        ]

        private mutating func decide(atEnd: Bool) -> [Event] {
            // Lines end at LF, as in the wire format; a CR before it is just whitespace.
            let scalars = pending.unicodeScalars
            var lineStart = scalars.startIndex
            var lineEnd = scalars[lineStart...].firstIndex(of: "\n")
            while let end = lineEnd, scalars[lineStart..<end].allSatisfy(\.properties.isWhitespace) {
                lineStart = scalars.index(after: end)
                lineEnd = scalars[lineStart...].firstIndex(of: "\n")
            }
            // Case, spaces and brackets around the marker don't matter.
            let key = String(scalars[lineStart..<(lineEnd ?? scalars.endIndex)])
                .filter { !$0.isWhitespace }
                .uppercased()
            if lineEnd == nil, !atEnd, Self.markers.keys.contains(where: { $0.hasPrefix(key) }) {
                return []
            }
            guard let mode = Self.markers[key] else { return start(.answer, text: pending) }
            return start(mode, text: lineEnd.map { String(scalars[scalars.index(after: $0)...]) } ?? "")
        }

        private mutating func start(_ marked: Mode, text: String) -> [Event] {
            decided = true
            pending = ""
            // A read-only selection has nowhere to paste: whatever the model says, it is answered.
            let mode = site == .readOnly ? .answer : marked
            return text.isEmpty ? [.mode(mode)] : [.mode(mode), .text(text)]
        }
    }
}
