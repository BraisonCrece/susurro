import AppKit

/// Tracks the dictation trigger (Right Option), the command trigger (configurable global
/// shortcut), and the cancel key (Left Option).
///
/// Modifiers are used on purpose for dictation so no gesture ever types a character into
/// the focused app, which means no event suppression / event tap is required — everything
/// rides passive NSEvent monitors.
final class HotkeyManager {
    var onPress: ((SessionMode) -> Void)?
    var onRelease: (() -> Void)?
    var onLatch: (() -> Void)?
    /// The recording in progress must be discarded without transcribing: either the cancel
    /// key was tapped, or the "trigger" turned out to be a keyboard shortcut.
    var onCancel: (() -> Void)?

    private let triggerKeyCode: UInt16 = 61          // Right Option (⌥)
    private let cancelKeyCode: UInt16 = 58           // Left Option (⌥)
    // The generic .option flag stays set while EITHER Option key is down, which would make
    // a trigger release invisible when the other Option is also held. The per-side device
    // bits (NX_DEVICELALTKEYMASK / NX_DEVICERALTKEYMASK, stable since NeXT) disambiguate.
    private static let rightOptionMask: UInt = 0x40
    private static let leftOptionMask: UInt = 0x20

    private var gesture = DictationGesture()
    private var monitors: [Any] = []

    func start() {
        let taps: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.handleFlags(event)
            },
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                self?.handleFlags(event)
                return event
            },
            NSEvent.addGlobalMonitorForEvents(matching: taps) { [weak self] _ in
                self?.gesture.noticeOtherInput()
            },
            NSEvent.addLocalMonitorForEvents(matching: taps) { [weak self] event in
                self?.gesture.noticeOtherInput()
                return event
            },
        ].compactMap { $0 }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    func commandTrigger(pressed: Bool) {
        fire(gesture.trigger(mode: .command, pressed: pressed, at: Date()))
    }

    /// The recording ended or was refused outside the gesture (the safety cap, a press
    /// while busy, a microphone that won't start): resolve the phase so the next press
    /// starts fresh instead of acting on stale state.
    func endGesture() {
        gesture.end()
    }

    private func handleFlags(_ event: NSEvent) {
        switch event.keyCode {
        case triggerKeyCode:
            fire(gesture.trigger(mode: .dictation,
                                 pressed: event.modifierFlags.rawValue & Self.rightOptionMask != 0,
                                 at: Date()))
        case cancelKeyCode:
            fire(gesture.cancelKey(pressed: event.modifierFlags.rawValue & Self.leftOptionMask != 0))
        default:
            break
        }
    }

    private func fire(_ signal: DictationGesture.Signal?) {
        switch signal {
        case .press(let mode): onPress?(mode)
        case .release: onRelease?()
        case .latch: onLatch?()
        case .cancel: onCancel?()
        case nil: break
        }
    }
}

struct DictationGesture {
    enum Signal: Equatable { case press(SessionMode), release, latch, cancel }

    private enum Phase {
        case idle
        /// Trigger physically held, recording. `dirty` flips when any other key or click
        /// arrives mid-hold on a bare-modifier dictation trigger (⌥2 → "@").
        case holding(mode: SessionMode, since: Date, dirty: Bool)
        /// A clean tap latched the recording on, hands-free, until the next tap.
        case latched(mode: SessionMode)
        /// The gesture already resolved (cancel, latched stop, external cap) but the
        /// trigger is still physically down; its release must not fire anything.
        case draining(mode: SessionMode)
    }

    /// Releases under this are a tap (→ latch), over it a push-to-talk (→ process).
    /// Nothing is lost at the boundary: the speech gate already discards recordings
    /// shorter than 0.4 s, so a sub-threshold hold never produced text anyway.
    private static let tapThreshold: TimeInterval = 0.4

    private var phase = Phase.idle
    private var cancelDown = false

    mutating func trigger(mode: SessionMode = .dictation, pressed: Bool, at time: Date) -> Signal? {
        switch (phase, pressed) {
        case (.idle, true):
            phase = .holding(mode: mode, since: time, dirty: false)
            return .press(mode)
        case (.latched(let active), true) where active == mode:
            // The tap that closes a latched session, resolved on key-down for
            // immediacy; its release is drained.
            phase = .draining(mode: active)
            return .release
        case let (.holding(active, since, dirty), false) where active == mode:
            return release(mode: active, heldSince: since, dirty: dirty, at: time)
        case (.draining(let active), false) where active == mode:
            phase = .idle
            return nil
        default:
            return nil
        }
    }

    mutating func cancelKey(pressed: Bool) -> Signal? {
        let wasDown = cancelDown
        cancelDown = pressed
        // Only the down transition cancels, and only mid-recording; a Left Option typed
        // on its own (symbols, shortcuts) stays none of our business.
        guard pressed, !wasDown else { return nil }
        switch phase {
        case .holding(let mode, _, _):
            phase = .draining(mode: mode)
            return .cancel
        case .latched:
            phase = .idle
            return .cancel
        case .idle, .draining:
            return nil
        }
    }

    mutating func noticeOtherInput() {
        guard case let .holding(.dictation, since, false) = phase else { return }
        phase = .holding(mode: .dictation, since: since, dirty: true)
    }

    mutating func end() {
        switch phase {
        case .latched: phase = .idle
        case .holding(let mode, _, _): phase = .draining(mode: mode)
        case .idle, .draining: break
        }
    }

    private mutating func release(mode: SessionMode, heldSince since: Date, dirty: Bool,
                                  at time: Date) -> Signal {
        guard !dirty else {
            phase = .idle
            return .cancel
        }
        guard time.timeIntervalSince(since) >= Self.tapThreshold else {
            phase = .latched(mode: mode)
            return .latch
        }
        phase = .idle
        return .release
    }
}
