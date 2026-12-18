import Foundation

struct Utterance: Hashable, Sendable {
    let text: String
    let language: String
    let pace: Pronunciation.Pace

    private static let wordsInAPhrase = 3

    var instructions: String {
        let language = Self.englishName(of: language)
        switch pace {
        case .slow:
            return "Say this slowly and clearly in \(language), syllable by syllable, like a patient language teacher. "
                + "Do not add any words."
        case .natural where isSentence:
            return "Read this naturally and clearly in \(language), like a native speaker."
        case .natural:
            return "Pronounce this clearly in \(language), like a native speaker."
        }
    }

    private var isSentence: Bool {
        text.split(whereSeparator: \.isWhitespace).count > Self.wordsInAPhrase
    }

    private static func englishName(of language: String) -> String {
        Locale(identifier: "en").localizedString(forIdentifier: language) ?? language
    }
}

extension Pronunciation {
    var utterance: Utterance {
        Utterance(text: text, language: language, pace: pace)
    }
}

enum VoiceError: LocalizedError, Equatable {
    case unreadable
    case silent
    case unplayable

    var errorDescription: String? {
        switch self {
        case .unreadable: "La voz llegó en un formato desconocido"
        case .silent: "La voz llegó sin sonido"
        case .unplayable: "No se pudo reproducir la voz"
        }
    }
}

protocol Voice: Sendable {
    func speak(_ utterance: Utterance) async throws -> SpokenClip
}

struct GeminiVoice: Voice {
    static let model = "google/gemini-3.8-flash-tts"
    static let speaker = "Kore"

    let config: Config

    func speak(_ utterance: Utterance) async throws -> SpokenClip {
        let wav = try await GroqClient(config: config)
            .speech(text: utterance.text, instructions: utterance.instructions, model: Self.model, voice: Self.speaker)
        guard let voice = try SpokenClip(wav: wav).trimmingSilence() else { throw VoiceError.silent }
        return voice
    }
}

/// Sixteen-bit mono audio, as Gemini speaks it.
struct SpokenClip: Equatable, Sendable {
    let samples: [Int16]
    let sampleRate: Int

    private static let window: TimeInterval = 0.01
    private static let breathBefore: TimeInterval = 0.04
    private static let breathAfter: TimeInterval = 0.08
    private static let voicedShareOfTheLoudest = 0.04
    private static let quietestVoice = 100.0
    private static let quietestBar = 0.08
    private static let barContrast = 0.6

    var duration: TimeInterval {
        Double(samples.count) / Double(sampleRate)
    }

    func trimmingSilence() -> SpokenClip? {
        let width = max(1, Int(Double(sampleRate) * Self.window))
        let loudness = stride(from: 0, to: samples.count, by: width).map { Self.rms(of: samples[$0..<min($0 + width, samples.count)]) }
        guard let loudest = loudness.max(), loudest >= Self.quietestVoice else { return nil }
        let voiced = loudness.indices.filter { loudness[$0] > loudest * Self.voicedShareOfTheLoudest }
        guard let first = voiced.first, let last = voiced.last else { return nil }
        let start = max(0, first * width - frames(in: Self.breathBefore))
        let end = min(samples.count, (last + 1) * width + frames(in: Self.breathAfter))
        return SpokenClip(samples: Array(samples[start..<end]), sampleRate: sampleRate)
    }

    func peaks(count: Int) -> [Double] {
        let bars = (0..<count).map { bar in
            Self.rms(of: samples[samples.count * bar / count..<samples.count * (bar + 1) / count])
        }
        let loudest = bars.max() ?? 0
        return bars.map { bar in
            loudest > 0 ? max(Self.quietestBar, pow(bar / loudest, Self.barContrast)) : Self.quietestBar
        }
    }

    private func frames(in seconds: TimeInterval) -> Int {
        Int((Double(sampleRate) * seconds).rounded())
    }

    private static func rms(of slice: ArraySlice<Int16>) -> Double {
        guard !slice.isEmpty else { return 0 }
        let energy = slice.reduce(0.0) { sum, sample in sum + Double(sample) * Double(sample) }
        return (energy / Double(slice.count)).squareRoot()
    }
}

extension SpokenClip {
    private static let pcm: UInt16 = 1
    private static let bitsPerSample: UInt16 = 16

    init(wav: Data) throws {
        let bytes = [UInt8](wav)
        guard bytes.count >= 12, bytes.ascii(at: 0) == "RIFF", bytes.ascii(at: 8) == "WAVE" else {
            throw VoiceError.unreadable
        }
        var format: (channels: Int, sampleRate: Int)?
        var offset = 12
        while offset + 8 <= bytes.count {
            let id = bytes.ascii(at: offset)
            let size = Int(bytes.uint32(at: offset + 4))
            let body = offset + 8
            switch id {
            case "fmt " where body + 16 <= bytes.count:
                guard bytes.uint16(at: body) == Self.pcm, bytes.uint16(at: body + 14) == Self.bitsPerSample else {
                    throw VoiceError.unreadable
                }
                format = (Int(bytes.uint16(at: body + 2)), Int(bytes.uint32(at: body + 4)))
            case "data":
                guard let format, format.channels > 0, format.sampleRate > 0 else { throw VoiceError.unreadable }
                let end = min(bytes.count, body + size)
                let frame = 2 * format.channels
                let samples = stride(from: body, to: end - frame + 1, by: frame).map { Int16(bitPattern: bytes.uint16(at: $0)) }
                self.init(samples: samples, sampleRate: format.sampleRate)
                return
            default:
                break
            }
            offset = body + size + size % 2
        }
        throw VoiceError.unreadable
    }

    var wav: Data {
        let audio = samples.count * 2
        var data = Data(capacity: 44 + audio)
        data.append(ascii: "RIFF")
        data.append(littleEndian: UInt32(36 + audio))
        data.append(ascii: "WAVE")
        data.append(ascii: "fmt ")
        data.append(littleEndian: UInt32(16))
        data.append(littleEndian: Self.pcm)
        data.append(littleEndian: UInt16(1))
        data.append(littleEndian: UInt32(sampleRate))
        data.append(littleEndian: UInt32(sampleRate * 2))
        data.append(littleEndian: UInt16(2))
        data.append(littleEndian: Self.bitsPerSample)
        data.append(ascii: "data")
        data.append(littleEndian: UInt32(audio))
        for sample in samples { data.append(littleEndian: sample) }
        return data
    }
}

private extension [UInt8] {
    func ascii(at offset: Int) -> String {
        String(decoding: self[offset..<offset + 4], as: UTF8.self)
    }

    func uint16(at offset: Int) -> UInt16 {
        UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }

    func uint32(at offset: Int) -> UInt32 {
        (0..<4).reduce(0) { value, byte in value | UInt32(self[offset + byte]) << (8 * byte) }
    }
}

private extension Data {
    mutating func append(ascii text: String) {
        append(contentsOf: Array(text.utf8))
    }

    mutating func append<Integer: FixedWidthInteger>(littleEndian value: Integer) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
