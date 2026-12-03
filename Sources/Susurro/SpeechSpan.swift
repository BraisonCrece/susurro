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

    private static let frameDuration: TimeInterval = 0.02
    /// Shorter bursts are transients (a key click, a tap on the desk), not words.
    private static let minimumSpeechDuration: TimeInterval = 0.06
    /// Soft onsets and trailing consonants sit below the speech threshold; the margins keep them.
    private static let leadMargin: TimeInterval = 0.3
    private static let tailMargin: TimeInterval = 0.4

    init(in take: [Int16], sampleRate: Double) {
        let words = Self.sustainedSpeech(in: take, sampleRate: sampleRate)
        guard let first = words.first, let last = words.last else {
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

    private static func sustainedSpeech(in take: [Int16], sampleRate: Double) -> [Range<Int>] {
        let frameLength = frameDuration.samples(at: sampleRate)
        let minimumLength = minimumSpeechDuration.samples(at: sampleRate)
        return loudStretches(in: take, frameLength: frameLength).filter { $0.count >= minimumLength }
    }

    private static func loudStretches(in take: [Int16], frameLength: Int) -> [Range<Int>] {
        frames(of: take, length: frameLength)
            .filter { Loudness.isSpeech(Loudness.rms(of: take[$0])) }
            .reduce(into: []) { stretches, frame in stretches.joinOrAppend(frame) }
    }

    private static func frames(of take: [Int16], length: Int) -> [Range<Int>] {
        stride(from: 0, to: take.count, by: length).map { $0..<min($0 + length, take.count) }
    }
}

private extension Array where Element == Range<Int> {
    mutating func joinOrAppend(_ frame: Range<Int>) {
        if let last, last.upperBound == frame.lowerBound {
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
