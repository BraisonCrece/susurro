import AVFoundation

@MainActor
protocol Speaker: AnyObject {
    func play(_ clip: SpokenClip, finished: @escaping @MainActor () -> Void) throws
    func stop()
}

/// Brings the voice of the pronunciation on the card and plays it, remembering the voices it already heard.
@MainActor
final class Pronouncer {
    private enum Activity: Equatable {
        case resting
        case arriving(thenSpeaks: Bool)
        case speaking
    }

    private static let voicesRemembered = 50

    var onBusyChange: ((Bool) -> Void)?

    private let voice: () -> any Voice
    private let speaker: any Speaker
    private let describe: (Error) -> String
    private let now: () -> Date
    private let show: (PillVoice, Pronunciation) -> Void
    private var shown: Pronunciation?
    private var clips: [Utterance: SpokenClip] = [:]
    private var heard: [Utterance] = []
    private var arrival: Task<Void, Never>?
    private var activity = Activity.resting {
        didSet { if isBusy != (oldValue != .resting) { onBusyChange?(isBusy) } }
    }

    /// Fetching or playing a voice: the music other apps play stays paused meanwhile.
    var isBusy: Bool { activity != .resting }

    init(voice: @escaping () -> any Voice, speaker: any Speaker, describe: @escaping (Error) -> String,
         now: @escaping () -> Date = Date.init, show: @escaping (PillVoice, Pronunciation) -> Void) {
        self.voice = voice
        self.speaker = speaker
        self.describe = describe
        self.now = now
        self.show = show
    }

    func pronounce(_ pronunciation: Pronunciation) {
        quiet()
        shown = pronunciation
        speak(pronunciation)
    }

    func togglePlayback() {
        guard let shown, let clip = clips[shown.utterance] else { return }
        if activity == .speaking {
            stopSpeaking(clip, of: shown)
        } else if activity == .resting {
            play(clip, of: shown)
        }
    }

    func togglePace() {
        guard let shown else { return }
        pronounce(shown.at(shown.pace == .slow ? .natural : .slow))
    }

    func retry() {
        guard let shown, activity == .resting else { return }
        speak(shown)
    }

    /// Someone speaks to Susurro: the voice stops, and one still on its way waits for a press of play.
    func hush() {
        guard let shown else { return }
        switch activity {
        case .speaking: if let clip = clips[shown.utterance] { stopSpeaking(clip, of: shown) }
        case .arriving: activity = .arriving(thenSpeaks: false)
        case .resting: break
        }
    }

    /// The card is gone, and with it the pronunciation.
    func silence() {
        quiet()
        shown = nil
    }

    private func quiet() {
        arrival?.cancel()
        arrival = nil
        if activity == .speaking { speaker.stop() }
        activity = .resting
    }

    private func speak(_ pronunciation: Pronunciation) {
        if let clip = clips[pronunciation.utterance] {
            play(clip, of: pronunciation)
        } else {
            fetch(pronunciation)
        }
    }

    private func fetch(_ pronunciation: Pronunciation) {
        activity = .arriving(thenSpeaks: true)
        show(.arriving, pronunciation)
        let voice = voice()
        arrival = Task { [weak self] in
            do {
                let clip = try await voice.speak(pronunciation.utterance)
                self?.remember(clip, for: pronunciation.utterance)
                guard !Task.isCancelled else { return }
                self?.arrived(clip, for: pronunciation)
            } catch {
                guard !Task.isCancelled else { return }
                self?.failed(error, for: pronunciation)
            }
        }
    }

    private func arrived(_ clip: SpokenClip, for pronunciation: Pronunciation) {
        guard case .arriving(let thenSpeaks) = activity else { return }
        arrival = nil
        if thenSpeaks {
            play(clip, of: pronunciation)
        } else {
            rest(clip, of: pronunciation)
        }
    }

    private func failed(_ error: Error, for pronunciation: Pronunciation) {
        arrival = nil
        activity = .resting
        show(.failed(describe(error)), pronunciation)
    }

    private func play(_ clip: SpokenClip, of pronunciation: Pronunciation) {
        do {
            try speaker.play(clip) { [weak self] in self?.finished(clip, of: pronunciation) }
        } catch {
            return failed(error, for: pronunciation)
        }
        activity = .speaking
        show(.playing(peaks: clip.peaks(count: PillVoice.barCount), duration: clip.duration, since: now()),
             pronunciation)
    }

    private func finished(_ clip: SpokenClip, of pronunciation: Pronunciation) {
        guard activity == .speaking, shown == pronunciation else { return }
        rest(clip, of: pronunciation)
    }

    private func stopSpeaking(_ clip: SpokenClip, of pronunciation: Pronunciation) {
        speaker.stop()
        rest(clip, of: pronunciation)
    }

    private func rest(_ clip: SpokenClip, of pronunciation: Pronunciation) {
        activity = .resting
        show(.ready(peaks: clip.peaks(count: PillVoice.barCount), duration: clip.duration), pronunciation)
    }

    private func remember(_ clip: SpokenClip, for utterance: Utterance) {
        guard clips.updateValue(clip, forKey: utterance) == nil else { return }
        heard.append(utterance)
        if heard.count > Self.voicesRemembered { clips[heard.removeFirst()] = nil }
    }
}

/// Plays a clip through the Mac's speakers.
@MainActor
final class SystemSpeaker: NSObject, Speaker, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var finished: (@MainActor () -> Void)?

    func play(_ clip: SpokenClip, finished: @escaping @MainActor () -> Void) throws {
        stop()
        let player = try AVAudioPlayer(data: clip.wav)
        player.delegate = self
        guard player.play() else { throw VoiceError.unplayable }
        self.player = player
        self.finished = finished
    }

    func stop() {
        player?.stop()
        player = nil
        finished = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let ended = ObjectIdentifier(player)
        Task { @MainActor in self.ended(ended) }
    }

    private func ended(_ ended: ObjectIdentifier) {
        guard let player, ObjectIdentifier(player) == ended else { return }
        let finished = self.finished
        self.player = nil
        self.finished = nil
        finished?()
    }
}
