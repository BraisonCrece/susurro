import Foundation

enum Loudness {
    /// Linear RMS ≈ −45 dB: quieter audio counts as room noise, not speech.
    static let speechThreshold: Float = 0.006

    static func rms(of samples: some Collection<Int16>) -> Float {
        guard !samples.isEmpty else { return 0 }
        let energy = samples.reduce(Float(0)) { sum, sample in
            let level = Float(sample) / 32768
            return sum + level * level
        }
        return sqrt(energy / Float(samples.count))
    }

    static func isSpeech(_ rms: Float) -> Bool {
        rms > speechThreshold
    }
}

/// The stretch of a take that holds its words. Whisper invents closing phrases ("Thanks for
/// watching") on silence, so only this stretch is uploaded.
enum SpeechSpan: Equatable {
    case spoken(Range<Int>)
    /// Nothing to trim around: the take stays whole and the speech gate decides its fate.
    case silent

    private static let frameDuration: TimeInterval = 0.01
    /// Shorter bursts are transients (a key click, a tap on the desk), not words.
    private static let minimumSpeechDuration: TimeInterval = 0.06
    /// Words fade in and out below the speech threshold; softer sound next to speech still belongs to it.
    private static let softSpeechFloor: Float = 0.002
    private static let softSpeechHeadroom: Float = 2
    private static let roomNoisePercentile = 10
    private static let longestPauseWithinSpeech: TimeInterval = 0.5
    /// What fades below soft speech (a breath, a trailing consonant) is kept by the margins.
    private static let leadMargin: TimeInterval = 0.3
    private static let tailMargin: TimeInterval = 0.4

    init(in take: [Int16], sampleRate: Double) {
        let frames = Self.frames(of: take, sampleRate: sampleRate)
        let phrases = Self.spokenPhrases(in: frames, sampleRate: sampleRate)
        guard let first = phrases.first, let last = phrases.last else {
            self = .silent
            return
        }
        let start = first.lowerBound - Self.leadMargin.samples(at: sampleRate)
        let end = last.upperBound + Self.tailMargin.samples(at: sampleRate)
        self = .spoken(max(start, 0)..<min(end, take.count))
    }

    func trim(_ take: [Int16]) -> ArraySlice<Int16> {
        switch self {
        case .spoken(let span): take[span]
        case .silent: take[...]
        }
    }

    private static func spokenPhrases(in frames: [Frame], sampleRate: Double) -> [Range<Int>] {
        let speech = sustainedSpeech(in: frames, sampleRate: sampleRate)
        return phrases(in: frames, sampleRate: sampleRate).filter { phrase in
            speech.contains { phrase.overlaps($0) }
        }
    }

    private static func sustainedSpeech(in frames: [Frame], sampleRate: Double) -> [Range<Int>] {
        let minimumLength = minimumSpeechDuration.samples(at: sampleRate)
        return stretches(of: frames, louderThan: Loudness.speechThreshold).filter { $0.count >= minimumLength }
    }

    private static func phrases(in frames: [Frame], sampleRate: Double) -> [Range<Int>] {
        let longestPause = longestPauseWithinSpeech.samples(at: sampleRate)
        return stretches(of: frames, louderThan: softSpeechThreshold(in: frames), bridging: longestPause)
    }

    private static func softSpeechThreshold(in frames: [Frame]) -> Float {
        let clearOfRoomNoise = roomNoise(in: frames) * softSpeechHeadroom
        return min(max(softSpeechFloor, clearOfRoomNoise), Loudness.speechThreshold)
    }

    private static func roomNoise(in frames: [Frame]) -> Float {
        let levels = frames.map(\.level).sorted()
        return levels.dropFirst(levels.count * roomNoisePercentile / 100).first ?? 0
    }

    private static func stretches(of frames: [Frame], louderThan threshold: Float, bridging pause: Int = 0) -> [Range<Int>] {
        frames.filter { $0.level > threshold }
            .map(\.samples)
            .reduce(into: []) { stretches, frame in stretches.join(frame, bridging: pause) }
    }

    private static func frames(of take: [Int16], sampleRate: Double) -> [Frame] {
        let length = frameDuration.samples(at: sampleRate)
        return stride(from: 0, to: take.count, by: length).map { start in
            Frame(start..<min(start + length, take.count), of: take)
        }
    }

    private struct Frame {
        let samples: Range<Int>
        let level: Float

        init(_ samples: Range<Int>, of take: [Int16]) {
            self.samples = samples
            level = Loudness.rms(of: take[samples])
        }
    }
}

private extension Array where Element == Range<Int> {
    mutating func join(_ frame: Range<Int>, bridging pause: Int) {
        if let last, frame.lowerBound - last.upperBound <= pause {
            self[endIndex - 1] = last.lowerBound..<frame.upperBound
        } else {
            append(frame)
        }
    }
}

private extension TimeInterval {
    func samples(at sampleRate: Double) -> Int {
        Int((self * sampleRate).rounded())
    }
}
