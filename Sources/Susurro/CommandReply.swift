import Foundation

/// Unified Command Mode protocol used with Claude Code (handling selection edits, answers,
/// saved personal data, and external MCP actions such as MLog).
enum CommandReply {
    enum Mode: Equatable, Sendable {
        /// Paste replacement over an editable selection.
        case replace
        /// Stream/show Markdown in the Answer Card (questions, lists, ambiguity prompts).
        case answer
        /// Paste a saved datum or snippet locally from Keychain by catalog ID.
        case insert(id: String)
        /// An action finished cleanly; show a brief confirmation pill.
        case done
        /// The spoken instruction required selected text first.
        case needsSelection
        /// Asked for a personal datum not in Mis datos.
        case missing
        /// Could not perform the instruction; show a brief notice pill.
        case refuse
        /// Speak a text aloud in the card, in the marked language and pace.
        case pronounce(Pronunciation.Marker)
    }

    enum Event: Equatable, Sendable {
        case sessionID(String)
        case mode(Mode)
        case text(String)
    }

    /// Parses the first-line marker off a streamed reply. Unmarked text is buffered until
    /// `commitTurn()` / `finish()`, so pre-tool narration is discarded cleanly when a tool
    /// starts (`resetForNewTurn()`) and never leaks into the Answer Card.
    struct Parser: Sendable {
        private enum State: Equatable {
            case undecided(pending: String)
            case bufferingUnmarked(String)
            case decided(Mode)
        }

        /// Where the selection lives (`nil` when nothing is selected).
        let site: SelectionSite?
        private var state = State.undecided(pending: "")

        init(site: SelectionSite?) {
            self.site = site
        }

        /// True once the parser has emitted a mode or buffered unmarked text in the current turn.
        var hasTextOrMode: Bool {
            switch state {
            case .undecided(let pending): !pending.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .bufferingUnmarked(let text): !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .decided: true
            }
        }

        mutating func feed(_ chunk: String) -> [Event] {
            guard !chunk.isEmpty else { return [] }
            switch state {
            case .decided(.needsSelection):
                return []
            case .decided:
                return [.text(chunk)]
            case .bufferingUnmarked(let buffered):
                state = .bufferingUnmarked(buffered + chunk)
                return []
            case .undecided(let pending):
                return decide(pending + chunk, atEnd: false)
            }
        }

        /// Discards any pre-tool narration when Claude starts invoking a tool before emitting
        /// a final answer. Never resets once `.answer` has already started streaming into the card.
        mutating func resetForNewTurn() {
            if case .decided(.answer) = state { return }
            state = .undecided(pending: "")
        }

        /// Commits buffered unmarked text once a turn ends without tool use.
        mutating func commitTurn() -> [Event] {
            switch state {
            case .undecided(let pending):
                guard !pending.isEmpty else { return [] }
                return decide(pending, atEnd: true)
            case .bufferingUnmarked(let text):
                state = .decided(.answer)
                return text.isEmpty ? [] : [.mode(.answer), .text(text)]
            case .decided:
                return []
            }
        }

        mutating func finish() -> [Event] {
            commitTurn()
        }

        private static let exactMarkers: [String: Mode] = [
            "REPLACE": .replace, "[REPLACE]": .replace,
            "ANSWER": .answer, "[ANSWER]": .answer,
            "DONE": .done, "[DONE]": .done,
            "INSERT": .insert(id: ""), "[INSERT]": .insert(id: ""),
            "NEEDS_SELECTION": .needsSelection, "[NEEDS_SELECTION]": .needsSelection,
            "MISSING": .missing, "[MISSING]": .missing,
            "REFUSE": .refuse, "[REFUSE]": .refuse,
        ]

        private static let inlinePrefixes: [(prefix: String, mode: (String) -> Mode)] = [
            ("DONE", { _ in .done }),
            ("INSERT", { .insert(id: $0) }),
            ("MISSING", { _ in .missing }),
            ("REFUSE", { _ in .refuse }),
        ]

        private mutating func decide(_ pending: String, atEnd: Bool) -> [Event] {
            let scalars = pending.unicodeScalars
            var lineStart = scalars.startIndex
            var lineEnd = scalars[lineStart...].firstIndex(of: "\n")
            while let end = lineEnd, scalars[lineStart..<end].allSatisfy(\.properties.isWhitespace) {
                lineStart = scalars.index(after: end)
                lineEnd = scalars[lineStart...].firstIndex(of: "\n")
            }

            let rawLine = String(scalars[lineStart..<(lineEnd ?? scalars.endIndex)])
            let trimmedLine = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)

            if lineEnd == nil && !atEnd {
                if trimmedLine.isEmpty || couldBeMarkerLine(trimmedLine) {
                    state = .undecided(pending: pending)
                    return []
                }
                state = .bufferingUnmarked(pending)
                return []
            }

            let rest = lineEnd.map { String(scalars[scalars.index(after: $0)...]) } ?? ""
            if let (mode, inlinePayload) = parseMarkerLine(trimmedLine) {
                let body = combine(inlinePayload: inlinePayload, rest: rest)
                return start(mode, text: body)
            }

            if atEnd {
                state = .decided(.answer)
                return pending.isEmpty ? [] : [.mode(.answer), .text(pending)]
            }
            state = .bufferingUnmarked(pending)
            return []
        }

        private func couldBeMarkerLine(_ trimmed: String) -> Bool {
            let upper = trimmed.uppercased()
            let key = Self.markerKey(trimmed)
            if Self.exactMarkers.keys.contains(where: { $0.hasPrefix(key) }) {
                return true
            }
            if Pronunciation.Marker.couldStart(trimmed) {
                return true
            }
            let stripped = stripOuterBrackets(upper)
            for entry in Self.inlinePrefixes {
                if stripped == entry.prefix
                    || stripped.hasPrefix(entry.prefix + " ")
                    || stripped.hasPrefix(entry.prefix + ":")
                    || entry.prefix.hasPrefix(stripped) {
                    return true
                }
            }
            return false
        }

        private func parseMarkerLine(_ trimmed: String) -> (Mode, String?)? {
            if let exact = Self.exactMarkers[Self.markerKey(trimmed)] {
                return (exact, nil)
            }
            if let pronunciation = Pronunciation.Marker(line: trimmed) {
                return (.pronounce(pronunciation), nil)
            }
            let unwrapped = stripOuterBrackets(trimmed)
            let upper = unwrapped.uppercased()
            for entry in Self.inlinePrefixes {
                let prefix = entry.prefix
                guard upper.hasPrefix(prefix) else { continue }
                let after = unwrapped.index(unwrapped.startIndex, offsetBy: prefix.count)
                guard after < unwrapped.endIndex else { continue }
                let separator = unwrapped[after]
                guard separator == " " || separator == ":" || separator == "\t" else { continue }
                let payload = unwrapped[unwrapped.index(after: after)...]
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":")))
                return (entry.mode(payload), payload.isEmpty ? nil : payload)
            }
            return nil
        }

        /// A marker alone on its line: case, spaces and the colon Claude often closes it with don't matter.
        private static func markerKey(_ line: String) -> String {
            let compact = line.filter { !$0.isWhitespace }.uppercased()
            return compact.hasSuffix(":") ? String(compact.dropLast()) : compact
        }

        private func stripOuterBrackets(_ text: String) -> String {
            guard text.hasPrefix("["), text.hasSuffix("]"), text.count >= 2 else { return text }
            return String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }

        private func combine(inlinePayload: String?, rest: String) -> String {
            switch (inlinePayload, rest.isEmpty) {
            case (let payload?, true): return payload
            case (let payload?, false): return "\(payload)\n\(rest)"
            case (nil, _): return rest
            }
        }

        private mutating func start(_ marked: Mode, text: String) -> [Event] {
            let effective: Mode
            let body: String
            switch marked {
            case .replace:
                switch site {
                case .editable:
                    effective = .replace
                    body = text
                case .readOnly:
                    effective = .answer
                    body = text
                case nil:
                    effective = .needsSelection
                    body = ""
                }
            default:
                effective = marked
                body = text
            }
            state = .decided(effective)
            return body.isEmpty ? [.mode(effective)] : [.mode(effective), .text(body)]
        }
    }

    /// Translates parsed `CommandReply.Event`s into concrete UI & delivery steps.
    struct Router {
        enum Step: Equatable {
            case rememberSession(String)
            case openCard
            case appendToCard(String)
            case finishCard
            case failCard(String)
            case pasteReplacement(String)
            case pasteSavedItem(id: String)
            case pronounce(Pronunciation)
            case confirm(String)
            case refuse(String)
            case noSavedData
        }

        private static let missingLength = 22
        private let catalog: DataCatalog
        private let inOpenCard: Bool
        private var mode: Mode?
        private var buffer = ""

        init(catalog: DataCatalog, inOpenCard: Bool = false) {
            self.catalog = catalog
            self.inOpenCard = inOpenCard
        }

        mutating func handle(_ event: Event) -> [Step] {
            switch event {
            case .sessionID(let id):
                return [.rememberSession(id)]
            case .mode(let mode):
                self.mode = mode
                return mode == .answer ? [.openCard] : []
            case .text(let text) where mode == .answer:
                return [.appendToCard(text)]
            case .text(let text):
                buffer += text
                return []
            }
        }

        mutating func finish() -> [Step] {
            switch mode {
            case .answer:
                return [.finishCard]
            case .replace:
                if let text = DictationPipeline.normalizeCommandOutput(buffer) {
                    return [.pasteReplacement(text)]
                }
                return fail(DictationPipeline.EmptyRefinement().localizedDescription)
            case .insert(let inlineID):
                let candidate = inlineID.isEmpty
                    ? buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    : inlineID
                let cleanID = candidate.components(separatedBy: .whitespacesAndNewlines).first ?? ""
                if !cleanID.isEmpty, catalog.item(withID: cleanID) != nil {
                    return [.pasteSavedItem(id: cleanID)]
                }
                return catalog.isEmpty ? [.noSavedData] : [.refuse("No lo tengo guardado")]
            case .done:
                return [.confirm(Self.cleanSummary(buffer))]
            case .needsSelection:
                return [.refuse("Selecciona texto primero")]
            case .missing:
                let what = buffer
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty } ?? ""
                guard !catalog.isEmpty else { return [.noSavedData] }
                guard !what.isEmpty else { return [.refuse("No lo tengo guardado")] }
                let clipped = what.count > Self.missingLength ? String(what.prefix(Self.missingLength)) + "…" : what
                return [.refuse("No tengo «\(clipped)» guardado")]
            case .refuse:
                let reason = Self.cleanSummary(buffer, fallback: "No se pudo completar la acción")
                return inOpenCard ? [.failCard(reason)] : [.refuse(reason)]
            case .pronounce(let marker):
                if let pronunciation = Pronunciation(marker, body: buffer) { return [.pronounce(pronunciation)] }
                return fail(Pronunciation.nothingToSpeak)
            case nil:
                return fail(DictationPipeline.EmptyRefinement().localizedDescription)
            }
        }

        func fail(_ reason: String) -> [Step] {
            mode == .answer || inOpenCard ? [.failCard(reason)] : [.refuse(reason)]
        }

        private static func cleanSummary(_ raw: String, fallback: String = "Hecho") -> String {
            var line = raw
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
            for prefix in ["✓ ", "✔ ", "✅ "] where line.hasPrefix(prefix) {
                line = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
            if line.count >= 2, line.hasPrefix("\""), line.hasSuffix("\"") {
                line = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
            }
            return line.isEmpty ? fallback : line
        }
    }
}
