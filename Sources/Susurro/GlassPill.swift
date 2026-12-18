import AppKit
import os
import SwiftUI

enum PillState: Equatable {
    case holding
    case handsFree
    case commandHolding
    case commandHandsFree
    case processing
    case failed(String)
    case confirmed(String)
    /// The answer card, sized by `PillLayout.streamingCardSize` while its answer streams in
    /// and by `PillLayout.cardSize` once the answer is whole.
    case answering(CGSize)

    var isListening: Bool {
        switch self {
        case .holding, .handsFree, .commandHolding, .commandHandsFree: true
        case .processing, .failed, .confirmed, .answering: false
        }
    }

    var isAnswer: Bool {
        if case .answering = self { true } else { false }
    }

    var isCommand: Bool {
        self == .commandHolding || self == .commandHandsFree
    }

    var isFailure: Bool {
        if case .failed = self { true } else { false }
    }

    var isConfirmation: Bool {
        if case .confirmed = self { true } else { false }
    }

    var isNotice: Bool {
        isFailure || isConfirmation
    }

    var accessibilityLabel: String {
        switch self {
        case .holding: "Grabando"
        case .handsFree: "Grabando en manos libres"
        case .commandHolding: "Modo comando"
        case .commandHandsFree: "Modo comando en manos libres"
        case .processing: "Procesando"
        case .failed(let reason): "Error: \(reason)"
        case .confirmed(let summary): summary
        case .answering: "Respuesta de Susurro"
        }
    }
}

@MainActor
final class GlassPill {
    private static let log = Logger(subsystem: "com.local.susurro", category: "overlay")
    private static let visibilityAudit: TimeInterval = 0.35
    private static let copiedFor: TimeInterval = 1.5
    private static let keyboardCheck: TimeInterval = 0.1
    private(set) var panel = GlassPillPanel()
    private let display = PillDisplay()
    private let level = PillLevel()
    private let answer = PillAnswer()
    private let cardLayout = PillLayout(scale: 1, measuringAnswer: AnswerMarkdown.size(of:width:),
                                        measuringPronunciation: PronunciationText.size(of:width:))
    private let motion: PillMotionPreference
    private var lifecycle = PillLifecycle()
    /// The reader closed the card with × or Esc: whatever still feeds it should stop.
    var onCloseAnswer: (() -> Void)?
    /// The reader asked the pronunciation's voice to play or stop, to change its pace, or to try again.
    var onVoiceControl: ((VoiceControl) -> Void)?

    enum VoiceControl {
        case playback
        case pace
        case retry
    }

    init(rhythm: PillRhythm = .live, motion: PillMotionPreference = .system) {
        self.motion = motion
        let actions = PillCardActions(copy: { [weak self] in self?.copyAnswer() },
                                      close: { [weak self] in self?.closeFromTheCard() },
                                      playback: { [weak self] in self?.onVoiceControl?(.playback) },
                                      pace: { [weak self] in self?.onVoiceControl?(.pace) },
                                      retry: { [weak self] in self?.onVoiceControl?(.retry) })
        let host = NSHostingView(rootView: GlassPillView(display: display, level: level, rhythm: rhythm,
                                                         answer: answer, actions: actions))
        host.sizingOptions = []
        panel.contentView = host
        panel.onClose = { [weak self] in self?.closeFromTheCard() }
        followDisplayEnvironment()
    }

    func showHolding() { show(.holding) }

    func showHandsFree() { show(.handsFree) }

    func showCommandHolding() { show(.commandHolding) }

    func showCommandHandsFree() { show(.commandHandsFree) }

    func showProcessing() { show(.processing) }

    func showError(_ reason: String) { show(.failed(reason)) }

    func showConfirmation(_ summary: String) { show(.confirmed(summary)) }

    func hide() { send(.hide) }

    func cancel() {
        level.silence()
        send(.cancel)
    }

    nonisolated func update(level rms: Float) {
        Task { @MainActor [weak self] in self?.hear(rms) }
    }

    // MARK: - Answer card

    /// Opens the card out of whatever the pill shows, or starts a new answer in the open card,
    /// whose words wait until the old answer has left.
    func showAnswer(instruction: String) {
        let replacing = lifecycle.showsCard
        changeHeader { answer.ask(instruction, holdingUntilTheOldAnswerLeaves: replacing) }
        presentAnswer()
        guard replacing else { return }
        let generation = answer.generation
        after(AnswerCard.oldAnswerLeaves) { pill in pill.releaseAnswer(generation) }
    }

    /// Opens the card on a pronunciation, or shows it in the open card once the old answer has left.
    func showPronunciation(_ pronunciation: Pronunciation, instruction: String) {
        let replacing = lifecycle.showsCard
        changeHeader { answer.pronounce(pronunciation, asked: instruction, holdingUntilTheOldAnswerLeaves: replacing) }
        presentAnswer()
        announce(pronunciation.text, priority: .medium)
        guard replacing else { return }
        let generation = answer.generation
        after(AnswerCard.oldAnswerLeaves) { pill in pill.releaseAnswer(generation) }
    }

    func showVoice(_ voice: PillVoice, of pronunciation: Pronunciation) {
        guard lifecycle.showsCard, answer.hear(voice, of: pronunciation) else { return }
        if case .failed(let reason) = voice { announce("Error: \(reason)", priority: .high) }
    }

    func appendAnswer(_ text: String) {
        guard lifecycle.showsCard else { return }
        answer.append(text)
        presentAnswer()
    }

    func finishAnswer() {
        guard lifecycle.showsCard else { return }
        answer.complete()
        presentAnswer()
        announce("Respuesta lista", priority: .medium)
    }

    /// What already arrived stays, with the reason under it.
    func failAnswer(_ reason: String) {
        guard lifecycle.showsCard else { return }
        answer.fail(reason)
        presentAnswer()
        announce("Error: \(reason)", priority: .high)
    }

    /// A follow-up is being recorded: the header hears it and the answer steps back.
    func listenForFollowUp() {
        guard lifecycle.showsCard else { return }
        changeHeader { answer.listen() }
    }

    func thinkAboutFollowUp() {
        guard lifecycle.showsCard else { return }
        display.waveStart = .now + Self.headerChange.duration
        changeHeader { answer.think() }
    }

    func cancelFollowUp() {
        guard lifecycle.showsCard else { return }
        changeHeader { answer.stopListening() }
    }

    func closeAnswer() { hide() }

    private static let headerChange = PillCurve.spring(0.25)

    private func changeHeader(_ change: () -> Void) {
        let curve = motion.reducesMotion ? PillCurve.easeInOut(0.15) : Self.headerChange
        withAnimation(curve.animation, change)
    }

    private func releaseAnswer(_ generation: Int) {
        guard answer.release(generation), lifecycle.showsCard else { return }
        presentAnswer()
    }

    /// While the answer streams in, the card keeps its width and only grows; once whole and
    /// shown, it settles into its size in one move.
    private func presentAnswer() {
        show(.answering(answerCardSize))
    }

    private var answerCardSize: CGSize {
        let failing = answer.failure != nil
        if let pronunciation = answer.pronunciation {
            return cardLayout.pronunciationCardSize(pronunciation, showingFailure: failing)
        }
        return answer.isComplete && !answer.isHolding
            ? cardLayout.cardSize(answer: answer.text, showingFailure: failing)
            : cardLayout.streamingCardSize(answer: answer.text, showingFailure: failing, growingFrom: shownCard)
    }

    private var shownCard: CGSize? {
        guard case .shown(.answering(let size)) = lifecycle.phase else { return nil }
        return size
    }

    private func copyAnswer() {
        guard answer.canCopy else { return }
        answer.copyAll()
        let copy = withAnimation(Self.headerChange.animation) { answer.markCopied() }
        after(Self.copiedFor) { pill in
            withAnimation(Self.headerChange.animation) { pill.answer.clearCopied(copy) }
        }
    }

    private func closeFromTheCard() {
        guard lifecycle.showsCard else { return }
        hide()
        onCloseAnswer?()
    }

    private func hear(_ rms: Float) {
        guard lifecycle.isListening || (lifecycle.showsCard && answer.header == .listening) else { return }
        level.hear(rms)
    }

    private func show(_ state: PillState) {
        let reducesMotion = motion.reducesMotion
        lifecycle.reducesMotion = reducesMotion
        display.reducesMotion = reducesMotion
        send(.show(state))
    }

    private func send(_ event: PillLifecycle.Event) {
        let showedCard = panel.showsCard
        for effect in lifecycle.handle(event) { perform(effect) }
        panel.showsCard = lifecycle.showsCard
        if showedCard, !panel.showsCard { returnTheKeyboard() }
    }

    /// While its text has focus, the nonactivating panel borrows the keyboard from the app in
    /// front: AppKit reports Susurro active, yet that app stays frontmost. A closing card
    /// hands the keyboard back as it starts to close, not once the panel orders out.
    private func returnTheKeyboard() {
        guard panel.isKeyWindow else { return }
        let front = NSWorkspace.shared.frontmostApplication.flatMap { $0 == .current ? nil : $0 }
        var handedBack = false
        if let front {
            NSApp.yieldActivation(to: front)
            handedBack = front.activate(from: .current)
        }
        if !handedBack { NSApp.deactivate() }
        let app = front?.bundleIdentifier ?? "none"
        Self.log.notice("card closing with the keyboard: returned to \(app, privacy: .public), allowed \(handedBack)")
        after(Self.keyboardCheck) { pill in
            let now = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
            Self.log.notice("""
                keyboard after the card: panel key \(pill.panel.isKeyWindow), Susurro active \(NSApp.isActive), \
                in front \(now, privacy: .public)
                """)
        }
    }

    private func perform(_ effect: PillLifecycle.Effect) {
        switch effect {
        case .placeUnderTheMouse: panel.place(on: .underTheMouse)
        case .keepOnItsScreen: panel.place(on: panel.screen ?? .underTheMouse)
        case .orderFront: orderFront()
        case .announce(let state): announce(state)
        case .animate(let scene, let curve): animate(to: scene, on: curve)
        case .dissolve(let curve, let request): dissolve(on: curve, for: request)
        case .wake(let event, let delay): after(delay) { pill in pill.send(event) }
        case .orderOut: panel.orderOut(nil)
        case .rebuildPanel: rebuildPanel()
        }
    }

    private func orderFront() {
        panel.orderFrontRegardless()
        after(Self.visibilityAudit) { pill in pill.auditVisibility() }
    }

    private func rebuildPanel() {
        Self.log.notice("rebuilding the pill panel")
        let stranded = panel
        panel = GlassPillPanel()
        panel.setFrame(stranded.frame, display: false)
        panel.onClose = stranded.onClose
        panel.contentView = stranded.contentView
        stranded.orderOut(nil)
    }

    private func announce(_ state: PillState) {
        announce(state.accessibilityLabel, priority: .high)
    }

    private func announce(_ text: String, priority: NSAccessibilityPriorityLevel) {
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: priority.rawValue])
    }

    private func animate(to scene: PillScene, on curve: PillCurve) {
        if scene.state == .processing, display.scene?.state != .processing {
            display.waveStart = .now + curve.duration
        }
        withAnimation(curve.animation) { display.scene = scene }
    }

    private func dissolve(on curve: PillCurve, for request: Int) {
        level.reset()
        withAnimation(curve.animation, completionCriteria: .removed) {
            display.scene = nil
        } completion: { [weak self] in
            self?.send(.glassRemoved(request: request))
        }
    }

    private func auditVisibility() {
        guard case .shown = lifecycle.phase else { return }
        let visibility = PanelVisibility(of: panel, showingGlass: display.scene != nil)
        guard !visibility.isEffective else { return }
        Self.log.error("pill presented but not visible: \(visibility.description, privacy: .public)")
        if visibility.isStrandedOffTheActiveSpace { send(.panelStranded) }
    }

    private func followDisplayEnvironment() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.activeSpaceDidChangeNotification] {
            _ = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.displayEnvironmentChanged(name.rawValue, send: .displayChanged) }
            }
        }
        _ = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                   object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.displayEnvironmentChanged("screens \(NSScreen.screens.map(\.frame))", send: .screensRearranged)
            }
        }
    }

    private func displayEnvironmentChanged(_ change: String, send event: PillLifecycle.Event) {
        Self.log.notice("display environment: \(change, privacy: .public)")
        send(event)
    }

    private func after(_ delay: TimeInterval, _ work: @escaping @MainActor (GlassPill) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self.map(work) }
        }
    }
}

@Observable
final class PillDisplay {
    var scene: PillScene?
    var reducesMotion = false
    var waveStart = Date.distantFuture
}

final class PillLevel {
    private static let responseTime: TimeInterval = 0.06
    private var target: CGFloat = 0
    private var shown: CGFloat = 0
    private var lastFrame: Date?

    func hear(_ rms: Float) {
        target = Self.loudness(of: rms)
    }

    func silence() {
        target = 0
    }

    func reset() {
        target = 0
        shown = 0
        lastFrame = nil
    }

    func loudness(at frame: Date) -> CGFloat {
        guard isNew(frame) else { return shown }
        shown += (target - shown) * progress(towards: frame)
        lastFrame = frame
        return shown
    }

    private func isNew(_ frame: Date) -> Bool {
        lastFrame.map { frame > $0 } ?? true
    }

    private func progress(towards frame: Date) -> CGFloat {
        guard let lastFrame else { return 1 }
        return 1 - exp(-frame.timeIntervalSince(lastFrame) / Self.responseTime)
    }

    private static func loudness(of rms: Float) -> CGFloat {
        let decibels = 20 * log10(max(rms, 1e-7))
        return CGFloat(min(1, max(0, (decibels + 52) / 32)))
    }
}

struct PillRhythm {
    static let live = PillRhythm(isFrozen: false)
    static let frozen = PillRhythm(isFrozen: true)
    private static let restingShape: [CGFloat] = [0.6, 0.85, 1, 0.85, 0.6]
    private static let pulsePeriod: TimeInterval = 1.6
    private static let wavePeriod: TimeInterval = 1.2
    private static let waveDelay: TimeInterval = 0.16
    let isFrozen: Bool

    func pulse(at date: Date) -> Double {
        isFrozen ? 1 : 0.875 + 0.125 * cos(2 * .pi * seconds(of: date) / Self.pulsePeriod)
    }

    func sway(ofBar bar: Int, at date: Date) -> CGFloat {
        isFrozen ? Self.restingShape[bar] : 0.75 + 0.25 * sin(seconds(of: date) * 6 + Double(bar) * 0.7)
    }

    func lift(ofDot dot: Int, at date: Date, since start: Date) -> CGFloat {
        let delayed = date.timeIntervalSince(start) - Double(dot) * Self.waveDelay
        return isFrozen || delayed < 0 ? 0 : max(0, sin(2 * .pi * delayed / Self.wavePeriod))
    }

    private func seconds(of date: Date) -> TimeInterval {
        date.timeIntervalSinceReferenceDate
    }
}

extension PillCurve {
    var animation: Animation {
        switch self {
        case .spring(let duration): .spring(duration: duration, bounce: 0)
        case .easeOut(let duration): .easeOut(duration: duration)
        case .easeInOut(let duration): .easeInOut(duration: duration)
        }
    }
}
