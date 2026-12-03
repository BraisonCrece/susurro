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
        guard !segments.isEmpty else {
            return ScreenedTranscript(text: transcription.text.trimmed,
                                      droppedSilentSegments: 0, droppedPhantomSegments: 0)
        }
        let voiced = segments.filter { !$0.isSilent }
        let spoken = voiced.droppingPhantomEdges()
        return ScreenedTranscript(text: spoken.map(\.text).joined().trimmed,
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
        PhantomPhrases.matches(text)
    }
}

private extension Array where Element == GroqClient.Transcription.Segment {
    func droppingPhantomEdges() -> ArraySlice<Element> {
        let withoutLeading = drop(while: \.isPhantom)
        guard let lastSpoken = withoutLeading.lastIndex(where: { !$0.isPhantom }) else { return [] }
        return withoutLeading[...lastSpoken]
    }
}

private enum PhantomPhrases {
    static func matches(_ text: String) -> Bool {
        let words = normalized(text)
        return known.contains(words) || words.contains(subtitleCredit)
    }

    private static let subtitleCredit = normalized("Amara.org")

    private static let known = Set([
        "Gracias por ver el vídeo",
        "Gracias por ver",
        "Muchas gracias por ver el vídeo",
        "Suscríbete al canal",
        "No olvides suscribirte",
        "Grazas por ver o vídeo",
        "Thanks for watching",
        "Thank you for watching",
        "Please subscribe",
        "Like and subscribe",
        "Obrigado por assistir",
        "Gràcies per veure el vídeo",
        "Merci d'avoir regardé",
        "Vielen Dank fürs Zuschauen",
        "Untertitel im Auftrag des ZDF",
        "Grazie per la visione"
    ].map(normalized))

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

private extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
