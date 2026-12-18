import Foundation

struct Pronunciation: Equatable, Sendable {
    enum Pace: Equatable, Sendable {
        case natural
        case slow
    }

    static let nothingToSpeak = "No entendí qué pronunciar"

    let text: String
    let language: String
    let meaning: String
    var pace: Pace = .natural

    var reply: String {
        [Marker(language: language, pace: pace).line, text, meaning]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    func at(_ pace: Pace) -> Pronunciation {
        Pronunciation(text: text, language: language, meaning: meaning, pace: pace)
    }
}

extension Pronunciation {
    /// The first line of a reply that asks to hear a text: `PRONOUNCE de-DE`, or `PRONOUNCE de-DE SLOW`.
    struct Marker: Equatable, Sendable {
        private static let keyword = "PRONOUNCE"
        private static let slowWord = "SLOW"

        let language: String
        let pace: Pace

        init(language: String, pace: Pace) {
            self.language = language
            self.pace = pace
        }

        init?(line: String) {
            let words = Self.unbracketed(line)
                .split { $0.isWhitespace || $0 == ":" }
                .map(String.init)
            guard (2...3).contains(words.count), words[0].uppercased() == Self.keyword,
                  let language = Self.languageTag(words[1]),
                  let pace = Self.pace(named: words.dropFirst(2).first) else { return nil }
            self.init(language: language, pace: pace)
        }

        static func couldStart(_ unfinishedLine: String) -> Bool {
            let start = unbracketed(unfinishedLine).uppercased()
            return keyword.hasPrefix(start) || start.hasPrefix(keyword + " ") || start.hasPrefix(keyword + ":")
        }

        var line: String {
            pace == .slow ? "\(Self.keyword) \(language) \(Self.slowWord)" : "\(Self.keyword) \(language)"
        }

        private static func unbracketed(_ line: String) -> String {
            line.trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                .trimmingCharacters(in: .whitespaces)
        }

        private static func pace(named word: String?) -> Pace? {
            switch word?.uppercased() {
            case nil: .natural
            case slowWord: .slow
            default: nil
            }
        }

        private static func languageTag(_ word: String) -> String? {
            guard word.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
            let locale = Locale(identifier: word)
            guard let code = locale.language.languageCode, Locale.LanguageCode.isoLanguageCodes.contains(code) else { return nil }
            return locale.identifier(.bcp47)
        }
    }

    /// The marker's body: the exact text to speak on its first line, what it means on the next ones.
    init?(_ marker: Marker, body: String) {
        let lines = body.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return nil }
        let text = Self.plain(first)
        guard !text.isEmpty else { return nil }
        self.init(text: text, language: marker.language,
                  meaning: Self.plain(lines.dropFirst().joined(separator: " ")), pace: marker.pace)
    }

    private static let wrappers: [(opening: String, closing: String)] = [
        ("**", "**"), ("*", "*"), ("_", "_"), ("«", "»"), ("“", "”"), ("„", "“"), ("\"", "\""), ("'", "'"),
    ]

    private static func plain(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        while let wrapper = wrappers.first(where: { text.count >= $0.opening.count + $0.closing.count
            && text.hasPrefix($0.opening) && text.hasSuffix($0.closing) }) {
            text = String(text.dropFirst(wrapper.opening.count).dropLast(wrapper.closing.count))
                .trimmingCharacters(in: .whitespaces)
        }
        return text
    }
}
