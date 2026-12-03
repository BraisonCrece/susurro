import Foundation

struct ScreenedTranscript: Equatable {
    let text: String
    let droppedSilentSegments: Int
    let droppedPhantomSegments: Int

    var droppedAnything: Bool { droppedSilentSegments + droppedPhantomSegments > 0 }
}

enum HallucinationGuard {
    static func screen(_ transcription: GroqClient.Transcription) -> ScreenedTranscript {
        let segments = transcription.segments
        let voiced = segments.filter { !$0.isSilent }
        let spoken = voiced.droppingPhantomEdges()
        let keptEverySegment = spoken.count == segments.count
        let text = keptEverySegment ? transcription.text : spoken.map(\.text).joined()
        return ScreenedTranscript(text: text.trimmed,
                                  droppedSilentSegments: segments.count - voiced.count,
                                  droppedPhantomSegments: voiced.count - spoken.count)
    }
}

private extension GroqClient.Transcription.Segment {
    // Whisper's own no-speech rule (openai/whisper, transcribe.py).
    var isSilent: Bool {
        guard let noSpeechProbability, let averageLogProbability else { return false }
        return noSpeechProbability > 0.6 && averageLogProbability < -1.0
    }

    var isPhantom: Bool {
        let words = text.foldedWords
        return VideoSignOff.matches(words) || SubtitleCredit.matches(words)
    }
}

private extension Array where Element == GroqClient.Transcription.Segment {
    func droppingPhantomEdges() -> ArraySlice<Element> {
        let withoutLeading = drop(while: \.isPhantom)
        guard let lastSpoken = withoutLeading.lastIndex(where: { !$0.isPhantom }) else { return [] }
        return withoutLeading[...lastSpoken]
    }
}

private enum VideoSignOff {
    static func matches(_ words: [String]) -> Bool {
        known.contains(words)
    }

    private static let known = Set([
        "Gracias por ver el vídeo",
        "Muchas gracias por ver el vídeo",
        "Suscríbete al canal",
        "No olvides suscribirte",
        "Grazas por ver o vídeo",
        "Gràcies per veure el vídeo",
        "Please subscribe",
        "Like and subscribe"
    ].map(\.foldedWords))
}

private enum SubtitleCredit {
    static func matches(_ words: [String]) -> Bool {
        isAmaraCommunityCredit(words) || words.starts(withAnyOf: zdfCommissions)
    }

    private static func isAmaraCommunityCredit(_ words: [String]) -> Bool {
        words.starts(withAnyOf: subtitleHeadings) && endsWithAmara(words)
    }

    private static func endsWithAmara(_ words: [String]) -> Bool {
        let credit = words.last == "community" ? words.dropLast() : words[...]
        return credit.suffix(2).elementsEqual(["amara", "org"])
    }

    private static let subtitleHeadings = [
        "Subtítulos", "Subtitulado", "Subtítols", "Subtitles", "Captions", "Legendas", "Legendado",
        "Sous-titres", "Untertitel", "Untertitelung", "Sottotitoli"
    ].map(\.foldedWords)

    private static let zdfCommissions = [
        "Untertitel im Auftrag des ZDF",
        "Untertitelung im Auftrag des ZDF"
    ].map(\.foldedWords)
}

private extension Array where Element == String {
    func starts(withAnyOf prefixes: [[String]]) -> Bool {
        prefixes.contains { starts(with: $0) }
    }
}

private extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var foldedWords: [String] {
        folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
