import CoreGraphics

struct PillGeometry: Equatable {
    var drop: CGRect?
    var voice: CGRect
    var sign: CGRect?
    var bars: [CGRect] = []
    var dots: [CGRect] = []
    var reason: CGRect?
}

struct PillScene: Equatable {
    enum Stage: Equatable {
        case budding, forming, shown, leaving
    }

    var state: PillState
    var stage: Stage = .shown
    var isFlattened = false

    var showsDropInk: Bool { stage == .forming || stage == .shown }
    var showsVoiceInk: Bool { stage == .shown }

    var leaving: PillScene {
        PillScene(state: state, stage: .leaving, isFlattened: isFlattened)
    }

    var flattened: PillScene {
        PillScene(state: state, stage: stage, isFlattened: true)
    }
}

struct PillInk: Equatable {
    var frame: CGRect
    var opacity: Double
}

struct PillMark: Equatable {
    var frame: CGRect
    var opacity: Double
    var hearing: CGFloat
    var wave: CGFloat
}

struct PillFailure: Equatable {
    var reason: String
    var warning: PillInk
    var text: PillInk
    var textSize: CGSize
}

struct PillConfirmation: Equatable {
    var message: String
    var check: PillInk
    var text: PillInk
    var textSize: CGSize
}

struct PillCard: Equatable {
    /// Where the card rests: its content lays out at this size while the glass morphs.
    var frame: CGRect
    /// The header and the answer, gone while the glass opens or closes.
    var presence: Double

    /// How far the card's top stands above the pill's: the content arrives and leaves riding it.
    var arrivalOffset: CGFloat { PillLayout.pillTop - frame.minY }
}

struct PillPose: Equatable {
    var drop: CGRect
    var voice: CGRect
    var recordingDot: PillInk
    var commandSign: PillInk
    var lock: PillInk
    var isCommand: Bool
    var marks: [PillMark]
    var failure: PillFailure?
    var confirmation: PillConfirmation? = nil
    var card: PillCard?
    /// Off while a card shows: the drop keeps the card's frame, to bud out of it again, but the
    /// card is a single glass.
    var drawsDrop = true
}

struct PillLayout {
    static let panel = CGRect(x: 0, y: 0, width: 520, height: 432)
    /// The pill lives at the bottom of the panel; the room above is for the answer card and its shadow.
    static let pillBand = CGRect(x: 0, y: panel.height - 96, width: panel.width, height: 96)
    static let dropGap: CGFloat = 3
    static let barCount = 5
    static let dotCount = 3
    static let waveHeight: CGFloat = 2
    static let lockSize = CGSize(width: 12, height: 14)
    static let commandSize = CGSize(width: 14, height: 14)
    static let warningSize = CGSize(width: 18, height: 16)
    static let cardTop: CGFloat = 10
    static let cardSide: CGFloat = 16
    static let cardBottom: CGFloat = 16
    static let cardHeader: CGFloat = 24
    static let cardHeaderGap: CGFloat = 6
    static let cardLine: CGFloat = 20
    static let cardFailureGap: CGFloat = 8
    static let playerGap: CGFloat = 12
    static let player: CGFloat = 32
    static let answerTextWidth = cardWidths.upperBound - 2 * cardSide

    private static let cardWidths: ClosedRange<CGFloat> = 260...440
    private static let pronunciationWidths: ClosedRange<CGFloat> = 320...cardWidths.upperBound
    private static let cardMaxHeight: CGFloat = 360
    private static let thickness: CGFloat = 32
    private static let restingHeight: CGFloat = 14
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
    private static let warningGap: CGFloat = 6
    private static let reasonHeight: CGFloat = 16
    private static let unlitInkScale: CGFloat = 0.85
    private static let unlitSignScale: CGFloat = 0.5
    private static let voiceSeed: CGFloat = 8

    let scale: CGFloat
    private let measure: (String) -> CGFloat
    private let measureAnswer: (String, CGFloat) -> CGSize
    private let measurePronunciation: (Pronunciation, CGFloat) -> CGSize

    /// `measuringAnswer` and `measuringPronunciation` lay their text out in a column of the given width.
    init(scale: CGFloat, measuring measure: @escaping (String) -> CGFloat = { _ in 0 },
         measuringAnswer measureAnswer: @escaping (String, CGFloat) -> CGSize = { _, _ in .zero },
         measuringPronunciation measurePronunciation: @escaping (Pronunciation, CGFloat) -> CGSize = { _, _ in .zero }) {
        self.scale = scale
        self.measure = measure
        self.measureAnswer = measureAnswer
        self.measurePronunciation = measurePronunciation
    }

    static func panelOrigin(onScreenWithVisibleFrame visible: CGRect) -> CGPoint {
        let glassBottom = panel.maxY - pillBand.midY - thickness / 2
        return CGPoint(x: (visible.midX - panel.width / 2).rounded(), y: (visible.minY + restingHeight - glassBottom).rounded())
    }

    /// The top of the resting pill's glass, where the card's content starts as it opens.
    static var pillTop: CGFloat { pillBand.midY - thickness / 2 }

    static var flatBarHeight: CGFloat { bar.width }

    static var tallestBar: CGFloat { bar.height }

    static func barHeight(loudness: CGFloat, sway: CGFloat) -> CGFloat {
        quietBarHeight + (bar.height - quietBarHeight) * loudness * sway
    }

    static func dot(ofMark mark: Int) -> Int {
        min(max(mark - 1, 0), dotCount - 1)
    }

    func geometry(of state: PillState) -> PillGeometry {
        switch state {
        case .holding: listening(showing: Self.recordingDot)
        case .commandHolding: listening(showing: Self.commandSize)
        case .handsFree, .commandHandsFree: listening(showing: Self.lockSize)
        case .processing: processing
        case .failed(let reason): notice(textWidth: evenWidth(measure(reason)))
        case .confirmed(let summary): notice(textWidth: evenWidth(measure(summary)))
        case .answering(let size): PillGeometry(voice: card(size))
        }
    }

    /// The card a whole answer settles into: as tall as its lines, and as wide as the widest
    /// card unless the answer is a single line, which the card hugs.
    func cardSize(answer: String, showingFailure: Bool) -> CGSize {
        let text = measureAnswer(answer, Self.answerTextWidth)
        let width = text.height > Self.cardLine ? Self.cardWidths.upperBound : evenWidth(text.width) + 2 * Self.cardSide
        return CGSize(width: min(max(width, Self.cardWidths.lowerBound), Self.cardWidths.upperBound),
                      height: cardHeight(holding: text, showingFailure: showingFailure))
    }

    /// While an answer streams in, the card stays at its widest so its words never reflow, and
    /// it only grows taller than the card it streams into.
    func streamingCardSize(answer: String, showingFailure: Bool, growingFrom shown: CGSize?) -> CGSize {
        let text = measureAnswer(answer, Self.answerTextWidth)
        return CGSize(width: Self.cardWidths.upperBound,
                      height: max(cardHeight(holding: text, showingFailure: showingFailure), shown?.height ?? 0))
    }

    /// A pronunciation's card hugs its text, with the player under it.
    func pronunciationCardSize(_ pronunciation: Pronunciation, showingFailure: Bool) -> CGSize {
        let natural = measurePronunciation(pronunciation, Self.answerTextWidth)
        let width = min(max(evenWidth(natural.width) + 2 * Self.cardSide, Self.pronunciationWidths.lowerBound),
                        Self.pronunciationWidths.upperBound)
        let text = measurePronunciation(pronunciation, width - 2 * Self.cardSide)
        let height = Self.cardChrome(showingFailure: showingFailure) + text.height.rounded(.up) + Self.playerGap + Self.player
        return CGSize(width: width, height: min(height, Self.cardMaxHeight))
    }

    /// The room a card of this height leaves its answer, under the header and above the failure line.
    static func answerHeight(inCardOf height: CGFloat, showingFailure: Bool) -> CGFloat {
        height - cardChrome(showingFailure: showingFailure)
    }

    private func cardHeight(holding text: CGSize, showingFailure: Bool) -> CGFloat {
        min(Self.cardChrome(showingFailure: showingFailure) + max(text.height.rounded(.up), Self.cardLine), Self.cardMaxHeight)
    }

    private static func cardChrome(showingFailure: Bool) -> CGFloat {
        let failure = showingFailure ? cardFailureGap + cardLine : 0
        return cardTop + cardHeader + cardHeaderGap + failure + cardBottom
    }

    private func card(_ size: CGSize) -> CGRect {
        let base = Self.pillBand.midY + Self.thickness / 2
        return CGRect(x: onPixelGrid(Self.panel.midX - size.width / 2), y: onPixelGrid(base - size.height),
                      width: size.width, height: size.height)
    }

    private func listening(showing sign: CGSize) -> PillGeometry {
        let (drop, voice) = listeningGlass
        return PillGeometry(drop: drop, voice: voice, sign: centered(sign, in: drop), bars: bars(in: voice))
    }

    private var processing: PillGeometry {
        let voice = capsule(width: Self.processingVoiceWidth)
        return PillGeometry(voice: voice, dots: dots(in: voice))
    }

    private func notice(textWidth: CGFloat) -> PillGeometry {
        let gap = textWidth > 0 ? Self.warningGap : 0
        let chrome = 2 * Self.inset + Self.warningSize.width + gap
        let voice = capsule(width: min(Self.widest, chrome + textWidth))
        let reason = CGSize(width: voice.width - chrome, height: Self.reasonHeight)
        let content = row(of: [Self.warningSize, reason], gap: gap, in: voice)
        return PillGeometry(voice: voice, sign: content[0], reason: content[1])
    }

    private var listeningGlass: (drop: CGRect, voice: CGRect) {
        let voice = CGSize(width: Self.listeningVoiceWidth, height: Self.thickness)
        let glass = row(of: [square(Self.thickness), voice], gap: Self.dropGap, in: Self.pillBand)
        return (glass[0], glass[1])
    }

    private func bars(in voice: CGRect) -> [CGRect] {
        row(of: Array(repeating: Self.bar, count: Self.barCount), gap: Self.barGap, in: voice)
    }

    private func dots(in voice: CGRect) -> [CGRect] {
        row(of: Array(repeating: Self.dot, count: Self.dotCount), gap: Self.dotGap, in: voice)
    }

    private func capsule(width: CGFloat) -> CGRect {
        centered(CGSize(width: width, height: Self.thickness), in: Self.pillBand)
    }

    private func centered(_ size: CGSize, in frame: CGRect) -> CGRect {
        row(of: [size], in: frame)[0]
    }

    private func row(of sizes: [CGSize], gap: CGFloat = 0, in frame: CGRect) -> [CGRect] {
        let length = sizes.map(\.width).reduce(0, +) + gap * CGFloat(sizes.count - 1)
        var left = onPixelGrid(frame.midX - length / 2)
        return sizes.map { size in
            let slot = CGRect(origin: CGPoint(x: left, y: onPixelGrid(frame.midY - size.height / 2)), size: size)
            left = slot.maxX + gap
            return slot
        }
    }

    private func onPixelGrid(_ points: CGFloat) -> CGFloat {
        (points * scale).rounded(.down) / scale
    }

    private func square(_ side: CGFloat) -> CGSize {
        CGSize(width: side, height: side)
    }

    private func evenWidth(_ width: CGFloat) -> CGFloat {
        (width / 2).rounded(.up) * 2
    }
}

extension PillLayout {
    func pose(of scene: PillScene) -> PillPose {
        guard !scene.state.isAnswer else { return cardPose(of: scene) }
        let rest = geometry(of: scene.state)
        let drop = dropGlass(of: scene, resting: rest)
        return PillPose(
            drop: drop,
            voice: voiceGlass(of: scene, resting: rest, beside: drop),
            recordingDot: dropInk(geometry(of: .holding).sign, lit: scene.state == .holding, in: drop, of: scene),
            commandSign: dropInk(geometry(of: .commandHolding).sign, lit: scene.state == .commandHolding, in: drop, of: scene),
            lock: dropInk(geometry(of: .handsFree).sign,
                          lit: scene.state == .handsFree || scene.state == .commandHandsFree,
                          in: drop, of: scene),
            isCommand: scene.state.isCommand,
            marks: marks(of: scene, resting: rest),
            failure: failure(of: scene, resting: rest),
            confirmation: confirmation(of: scene, resting: rest))
    }

    /// The processing pill that opened into the card, with its inks gone and its glass
    /// grown into the card, so nothing moves but the glass and the card's own words.
    private func cardPose(of scene: PillScene) -> PillPose {
        var pose = pose(of: PillScene(state: .processing, stage: .leaving))
        let frame = geometry(of: scene.state).voice
        pose.drop = frame
        pose.voice = frame
        pose.card = PillCard(frame: frame, presence: scene.stage == .shown ? 1 : 0)
        pose.drawsDrop = false
        return pose
    }

    private func dropGlass(of scene: PillScene, resting rest: PillGeometry) -> CGRect {
        guard scene.stage != .budding else { return capsule(width: Self.thickness) }
        return rest.drop ?? rest.voice
    }

    private func voiceGlass(of scene: PillScene, resting rest: PillGeometry, beside drop: CGRect) -> CGRect {
        guard scene.stage == .budding else { return rest.voice }
        let seed = Self.voiceSeed
        return CGRect(x: drop.maxX - seed, y: drop.midY - seed / 2, width: seed, height: seed)
    }

    private func dropInk(_ sign: CGRect?, lit: Bool, in drop: CGRect, of scene: PillScene) -> PillInk {
        let shows = lit && scene.showsDropInk
        let end = roundEnd(of: drop)
        let room = shows ? end : end.shrunk(by: Self.unlitSignScale)
        return PillInk(frame: (sign ?? .null).moved(from: listeningGlass.drop, to: room), opacity: shows ? 1 : 0)
    }

    private func roundEnd(of glass: CGRect) -> CGRect {
        CGRect(origin: glass.origin, size: square(glass.height))
    }

    private func marks(of scene: PillScene, resting rest: PillGeometry) -> [PillMark] {
        let marks = switch scene.state {
        case .holding, .handsFree, .commandHolding, .commandHandsFree:
            scene.isFlattened ? flattened(rest.bars) : hearing(rest.bars)
        case .processing: waving(rest.dots)
        case .failed, .confirmed, .answering: waving(dots(in: rest.voice)).map(\.stilled)
        }
        guard !scene.showsVoiceInk else { return marks }
        let room = rest.voice.shrunk(by: Self.unlitInkScale)
        return marks.map { $0.unlit(within: room, of: rest.voice) }
    }

    private func hearing(_ bars: [CGRect]) -> [PillMark] {
        bars.map { PillMark(frame: $0, opacity: 1, hearing: 1, wave: 0) }
    }

    private func flattened(_ bars: [CGRect]) -> [PillMark] {
        bars.map { PillMark(frame: centered(square(Self.flatBarHeight), in: $0), opacity: 1, hearing: 0, wave: 0) }
    }

    private func waving(_ dots: [CGRect]) -> [PillMark] {
        (0..<Self.barCount).map { mark in
            let isMiddle = (1...Self.dotCount).contains(mark)
            return PillMark(frame: dots[Self.dot(ofMark: mark)], opacity: isMiddle ? 1 : 0, hearing: 0, wave: Self.waveHeight)
        }
    }

    private func failure(of scene: PillScene, resting rest: PillGeometry) -> PillFailure? {
        guard case .failed(let reason) = scene.state, let inks = noticeInks(of: scene, resting: rest) else { return nil }
        return PillFailure(reason: reason, warning: inks.sign, text: inks.text, textSize: inks.textSize)
    }

    private func confirmation(of scene: PillScene, resting rest: PillGeometry) -> PillConfirmation? {
        guard case .confirmed(let message) = scene.state, let inks = noticeInks(of: scene, resting: rest) else { return nil }
        return PillConfirmation(message: message, check: inks.sign, text: inks.text, textSize: inks.textSize)
    }

    private func noticeInks(of scene: PillScene,
                            resting rest: PillGeometry) -> (sign: PillInk, text: PillInk, textSize: CGSize)? {
        guard let sign = rest.sign, let text = rest.reason else { return nil }
        let room = scene.showsVoiceInk ? rest.voice : rest.voice.shrunk(by: Self.unlitInkScale)
        let opacity: Double = scene.showsVoiceInk ? 1 : 0
        return (PillInk(frame: sign.moved(from: rest.voice, to: room), opacity: opacity),
                PillInk(frame: text.moved(from: rest.voice, to: room), opacity: opacity),
                text.size)
    }
}

private extension PillMark {
    var stilled: PillMark {
        PillMark(frame: frame, opacity: 0, hearing: 0, wave: 0)
    }

    func unlit(within room: CGRect, of voice: CGRect) -> PillMark {
        PillMark(frame: frame.moved(from: voice, to: room), opacity: 0, hearing: hearing, wave: wave)
    }
}

private extension CGRect {
    func shrunk(by factor: CGFloat) -> CGRect {
        insetBy(dx: width * (1 - factor) / 2, dy: height * (1 - factor) / 2)
    }

    func moved(from source: CGRect, to target: CGRect) -> CGRect {
        let stretch = target.width / source.width
        return CGRect(x: target.minX + (minX - source.minX) * stretch, y: target.minY + (minY - source.minY) * stretch,
                      width: width * stretch, height: height * stretch)
    }
}
