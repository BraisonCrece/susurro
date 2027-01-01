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
        /// The reply names a text to hear spoken; the selection stays untouched.
        case pronounce(Pronunciation.Marker)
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
            let line = String(scalars[lineStart..<(lineEnd ?? scalars.endIndex)])
            // Case, spaces and brackets around the marker don't matter.
            let key = line.filter { !$0.isWhitespace }.uppercased()
            if lineEnd == nil, !atEnd,
               Self.markers.keys.contains(where: { $0.hasPrefix(key) }) || Pronunciation.Marker.couldStart(line) {
                return []
            }
            let body = lineEnd.map { String(scalars[scalars.index(after: $0)...]) } ?? ""
            if let pronunciation = Pronunciation.Marker(line: line) { return start(.pronounce(pronunciation), text: body) }
            guard let mode = Self.markers[key] else { return start(.answer, text: pending) }
            return start(mode, text: body)
        }

        private mutating func start(_ marked: Mode, text: String) -> [Event] {
            decided = true
            pending = ""
            // A read-only selection has nowhere to paste: a rewrite of it is answered.
            let mode = site == .readOnly && marked == .replace ? .answer : marked
            return text.isEmpty ? [.mode(mode)] : [.mode(mode), .text(text)]
        }
    }

    /// What the reply does as it streams in: an answer shows in the card as it arrives, a
    /// rewrite is pasted only once it has arrived whole, and a failure never pastes.
    struct Router {
        enum Step: Equatable {
            case openCard
            case appendToCard(String)
            case finishCard
            case failCard(String)
            case paste(String)
            case pronounce(Pronunciation)
            case fail(String)
        }

        private let inOpenCard: Bool
        private var mode: Mode?
        private var body = ""

        /// A follow-up's card is already open, so even its early failures show there.
        init(inOpenCard: Bool = false) {
            self.inOpenCard = inOpenCard
        }

        mutating func handle(_ event: Event) -> [Step] {
            switch event {
            case .mode(let mode):
                self.mode = mode
                return mode == .answer ? [.openCard] : []
            case .text(let text) where mode == .answer:
                return [.appendToCard(text)]
            case .text(let text):
                body += text
                return []
            }
        }

        mutating func finish() -> [Step] {
            switch mode {
            case .answer: return [.finishCard]
            case .replace:
                if let text = DictationPipeline.normalizeCommandOutput(body) { return [.paste(text)] }
                return fail(DictationPipeline.EmptyRefinement().localizedDescription)
            case .pronounce(let marker):
                if let pronunciation = Pronunciation(marker, body: body) { return [.pronounce(pronunciation)] }
                return fail(Pronunciation.nothingToSpeak)
            case nil: return fail(DictationPipeline.EmptyRefinement().localizedDescription)
            }
        }

        func fail(_ reason: String) -> [Step] {
            mode == .answer || inOpenCard ? [.failCard(reason)] : [.fail(reason)]
        }
    }
}

/// The questions asked while the answer card stays open, so a follow-up such as
/// «¿y en inglés?» or «marca la primera como hecha» knows what it refers to.
/// Closing the card forgets it.
struct AnswerThread: Equatable {
    struct Turn: Equatable {
        let question: String
        var answer: String
    }

    let selection: String?
    var claudeSessionID: String?
    /// True when the card was opened through the unified Command Mode protocol (API + MCP),
    /// so voice follow-ups keep MCP tool access and DONE/ANSWER/PRONOUNCE markers.
    var usesCommandProtocol: Bool
    private(set) var turns: [Turn] = []

    init(selection: String? = nil, claudeSessionID: String? = nil, usesCommandProtocol: Bool = false) {
        self.selection = selection
        self.claudeSessionID = claudeSessionID
        self.usesCommandProtocol = usesCommandProtocol
    }

    mutating func ask(_ question: String) {
        turns.append(Turn(question: question, answer: ""))
    }

    mutating func hear(_ text: String) {
        guard !turns.isEmpty else { return }
        turns[turns.count - 1].answer += text
    }
}
