enum TextLayout: Equatable {
    case asDictated
    case paragraphs
}

enum Paragraphs {
    static let minimumWords = 50

    static func layout(for transcript: String, enabled: Bool, field: FieldKind) -> TextLayout {
        guard enabled, field != .singleLine, isLong(transcript) else { return .asDictated }
        return .paragraphs
    }

    private static func isLong(_ transcript: String) -> Bool {
        transcript.split(whereSeparator: \.isWhitespace).count >= minimumWords
    }
}
