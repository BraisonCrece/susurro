import CoreGraphics

struct PillGeometry: Equatable {
    var drop: CGRect?
    var voice: CGRect
    var sign: CGRect?
    var bars: [CGRect] = []
    var dots: [CGRect] = []
    var reason: CGRect?

    var group: CGRect { drop.map(voice.union) ?? voice }
}

enum PillLayout {
    static let panel = CGRect(x: 0, y: 0, width: 320, height: 96)
    static let dropGap: CGFloat = 3
    static let barCount = 5
    static let dotCount = 3

    private static let thickness: CGFloat = 32
    private static let widest: CGFloat = 300
    private static let listeningVoiceWidth: CGFloat = 57
    private static let processingVoiceWidth: CGFloat = 52
    private static let inset: CGFloat = 13
    private static let bar = CGSize(width: 3, height: 20)
    private static let barGap: CGFloat = 4
    private static let quietBarHeight: CGFloat = 6
    private static let dot = CGSize(width: 5, height: 5)
    private static let dotGap: CGFloat = 5
    private static let recordingDot = CGSize(width: 8, height: 8)
    private static let lock = CGSize(width: 12, height: 14)
    private static let warning = CGSize(width: 18, height: 16)
    private static let warningGap: CGFloat = 6
    private static let reasonHeight: CGFloat = 16

    static var flatBarHeight: CGFloat { bar.width }

    static func barHeight(loudness: CGFloat, sway: CGFloat) -> CGFloat {
        quietBarHeight + (bar.height - quietBarHeight) * loudness * sway
    }

    static func geometry(of state: PillState, measuring reasonWidth: (String) -> CGFloat) -> PillGeometry {
        switch state {
        case .holding: listening(showing: recordingDot)
        case .handsFree: listening(showing: lock)
        case .processing: processing
        case .failed(let reason): failure(reasonWidth: evenWidth(reasonWidth(reason)))
        }
    }

    private static func listening(showing sign: CGSize) -> PillGeometry {
        let glass = row(of: [square(thickness), CGSize(width: listeningVoiceWidth, height: thickness)], gap: dropGap, in: panel)
        let (drop, voice) = (glass[0], glass[1])
        return PillGeometry(drop: drop, voice: voice, sign: centered(sign, in: drop),
                            bars: row(of: Array(repeating: bar, count: barCount), gap: barGap, in: voice))
    }

    private static var processing: PillGeometry {
        let voice = capsule(width: processingVoiceWidth)
        return PillGeometry(voice: voice, dots: row(of: Array(repeating: dot, count: dotCount), gap: dotGap, in: voice))
    }

    private static func failure(reasonWidth: CGFloat) -> PillGeometry {
        let chrome = 2 * inset + warning.width + warningGap
        let voice = capsule(width: min(widest, chrome + reasonWidth))
        let reason = CGSize(width: voice.width - chrome, height: reasonHeight)
        let content = row(of: [warning, reason], gap: warningGap, in: voice)
        return PillGeometry(voice: voice, sign: content[0], reason: content[1])
    }

    private static func capsule(width: CGFloat) -> CGRect {
        centered(CGSize(width: width, height: thickness), in: panel)
    }

    private static func centered(_ size: CGSize, in frame: CGRect) -> CGRect {
        row(of: [size], in: frame)[0]
    }

    private static func row(of sizes: [CGSize], gap: CGFloat = 0, in frame: CGRect) -> [CGRect] {
        let length = sizes.map(\.width).reduce(0, +) + gap * CGFloat(sizes.count - 1)
        var left = (frame.midX - length / 2).rounded(.down)
        return sizes.map { size in
            let slot = CGRect(origin: CGPoint(x: left, y: (frame.midY - size.height / 2).rounded(.down)), size: size)
            left = slot.maxX + gap
            return slot
        }
    }

    private static func square(_ side: CGFloat) -> CGSize {
        CGSize(width: side, height: side)
    }

    private static func evenWidth(_ width: CGFloat) -> CGFloat {
        (width / 2).rounded(.up) * 2
    }
}
