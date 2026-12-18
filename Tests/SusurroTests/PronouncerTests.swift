import XCTest
@testable import Susurro

@MainActor
final class PronouncerTests: XCTestCase {
    private let kapital = Pronunciation(text: "Kapitalmaßnahmen", language: "de-DE", meaning: "operaciones corporativas")
    private let singular = Pronunciation(text: "die Kapitalmaßnahme", language: "de-DE", meaning: "la operación corporativa")
    private let clip = SpokenClip(samples: (0..<2400).map { Int16($0.isMultiple(of: 2) ? 9000 : -9000) }, sampleRate: 24000)
    private let slowClip = SpokenClip(samples: (0..<4800).map { Int16($0.isMultiple(of: 2) ? 9000 : -9000) }, sampleRate: 24000)
    private let now = Date(timeIntervalSinceReferenceDate: 1000)
    private var voice = FakeVoice()
    private var speaker = FakeSpeaker()
    private var shown: [(PillVoice, Pronunciation)] = []
    private var busy: [Bool] = []
    private lazy var pronouncer = makePronouncer()

    override func tearDown() async throws {
        await voice.hangUp()
    }

    func testThePronunciationWaitsForItsVoiceThenPlaysItAtOnce() async {
        pronouncer.pronounce(kapital)
        XCTAssertEqual(shown.last?.0, .arriving)
        XCTAssertTrue(pronouncer.isBusy)

        await voice.answer(kapital.utterance, with: clip)
        await until { self.speaker.played.count == 1 }

        XCTAssertEqual(speaker.played, [clip])
        XCTAssertEqual(shown.last?.0, .playing(peaks: clip.peaks(count: PillVoice.barCount), duration: clip.duration, since: now))
        XCTAssertEqual(shown.last?.1, kapital)
        XCTAssertTrue(pronouncer.isBusy)
    }

    func testOnceTheVoiceEndsItRestsReadyAndTheQuietIsOver() async {
        await pronounceAndHear(kapital, clip)
        speaker.finish()

        XCTAssertEqual(shown.last?.0, .ready(peaks: clip.peaks(count: PillVoice.barCount), duration: clip.duration))
        XCTAssertFalse(pronouncer.isBusy)
        XCTAssertEqual(busy, [true, false])
    }

    func testThePlayButtonStopsAPlayingVoiceAndReplaysAStillOneFromItsMemory() async {
        await pronounceAndHear(kapital, clip)

        pronouncer.togglePlayback()
        XCTAssertEqual(speaker.stops, 1)
        XCTAssertFalse(pronouncer.isBusy)
        XCTAssertEqual(shown.last?.0.isPlaying, false)

        pronouncer.togglePlayback()
        XCTAssertEqual(speaker.played, [clip, clip])
        XCTAssertEqual(shown.last?.0.isPlaying, true)
        let asked = await voice.asked
        XCTAssertEqual(asked, [kapital.utterance])
    }

    func testThePlayButtonDoesNothingWhileTheVoiceIsOnItsWay() {
        pronouncer.pronounce(kapital)
        pronouncer.togglePlayback()
        XCTAssertEqual(speaker.played, [])
        XCTAssertEqual(shown.last?.0, .arriving)
    }

    func testTheSlowPaceAsksForANewVoiceOnceAndThenSwitchesFromMemory() async {
        await pronounceAndHear(kapital, clip)

        pronouncer.togglePace()
        XCTAssertEqual(shown.last?.0, .arriving)
        XCTAssertEqual(shown.last?.1.pace, .slow)
        await voice.answer(kapital.at(.slow).utterance, with: slowClip)
        await until { self.speaker.played.count == 2 }
        XCTAssertEqual(speaker.played.last, slowClip)

        pronouncer.togglePace()
        XCTAssertEqual(speaker.played.last, clip)
        XCTAssertEqual(shown.last?.1.pace, .natural)
        pronouncer.togglePace()
        XCTAssertEqual(speaker.played.last, slowClip)

        let asked = await voice.asked
        XCTAssertEqual(asked, [kapital.utterance, kapital.at(.slow).utterance])
    }

    func testAPronunciationAlreadyHeardPlaysAtOnce() async {
        await pronounceAndHear(kapital, clip)
        pronouncer.pronounce(singular)
        pronouncer.pronounce(kapital)

        XCTAssertEqual(speaker.played, [clip, clip])
        XCTAssertEqual(shown.last?.0.isPlaying, true)
    }

    func testAVoiceThatFailsSaysWhyAndCanBeAskedAgain() async {
        pronouncer.pronounce(kapital)
        await voice.answer(kapital.utterance, with: URLError(.notConnectedToInternet))
        await until { if case .failed = self.shown.last?.0 { true } else { false } }

        XCTAssertEqual(shown.last?.0, .failed("sin red"))
        XCTAssertFalse(pronouncer.isBusy)

        pronouncer.retry()
        XCTAssertEqual(shown.last?.0, .arriving)
        await voice.answer(kapital.utterance, with: clip)
        await until { self.speaker.played.count == 1 }
        XCTAssertEqual(shown.last?.0.isPlaying, true)
    }

    func testAVoiceTheSpeakerCannotPlayFails() async {
        speaker.refuses = true
        pronouncer.pronounce(kapital)
        await voice.answer(kapital.utterance, with: clip)
        await until { if case .failed = self.shown.last?.0 { true } else { false } }
        XCTAssertFalse(pronouncer.isBusy)
    }

    func testAVoiceArrivingAfterTheCardClosedIsNeverHeard() async {
        pronouncer.pronounce(kapital)
        pronouncer.silence()
        XCTAssertFalse(pronouncer.isBusy)

        await voice.answer(kapital.utterance, with: clip)
        await settle()
        XCTAssertEqual(speaker.played, [])
        XCTAssertEqual(shown.count, 1)
    }

    func testAVoiceArrivingForAReplacedPronunciationIsNotPlayed() async {
        pronouncer.pronounce(kapital)
        pronouncer.pronounce(singular)

        await voice.answer(kapital.utterance, with: clip)
        await settle()
        XCTAssertEqual(speaker.played, [])
        XCTAssertEqual(shown.last?.1, singular)
        XCTAssertEqual(shown.last?.0, .arriving)
    }

    func testHushingStopsTheVoiceButKeepsItReady() async {
        await pronounceAndHear(kapital, clip)
        pronouncer.hush()

        XCTAssertEqual(speaker.stops, 1)
        XCTAssertFalse(pronouncer.isBusy)
        XCTAssertEqual(shown.last?.0, .ready(peaks: clip.peaks(count: PillVoice.barCount), duration: clip.duration))
    }

    func testAVoiceArrivingWhileSomeoneSpeaksWaitsForAPressOfPlay() async {
        pronouncer.pronounce(kapital)
        pronouncer.hush()
        await voice.answer(kapital.utterance, with: clip)
        await until { self.shown.last?.0 != .arriving }

        XCTAssertEqual(speaker.played, [])
        XCTAssertEqual(shown.last?.0, .ready(peaks: clip.peaks(count: PillVoice.barCount), duration: clip.duration))
        XCTAssertFalse(pronouncer.isBusy)
    }

    func testControlsWithNothingPronouncedDoNothing() {
        pronouncer.togglePlayback()
        pronouncer.togglePace()
        pronouncer.retry()
        XCTAssertTrue(shown.isEmpty)
        XCTAssertEqual(speaker.played, [])
    }

    // MARK: - Helpers

    private func makePronouncer() -> Pronouncer {
        let pronouncer = Pronouncer(voice: { [voice] in voice }, speaker: speaker, describe: { _ in "sin red" },
                                    now: { [now] in now }) { [unowned self] voice, pronunciation in
            shown.append((voice, pronunciation))
        }
        pronouncer.onBusyChange = { [unowned self] in busy.append($0) }
        return pronouncer
    }

    private func pronounceAndHear(_ pronunciation: Pronunciation, _ clip: SpokenClip) async {
        pronouncer.pronounce(pronunciation)
        await voice.answer(pronunciation.utterance, with: clip)
        await until { self.speaker.played.last == clip }
    }

    private func until(_ condition: @escaping @MainActor () -> Bool) async {
        for _ in 0..<1000 where !condition() {
            await Task.yield()
        }
        XCTAssertTrue(condition(), "never happened")
    }

    private func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }
}

private actor FakeVoice: Voice {
    private var waiting: [Utterance: CheckedContinuation<SpokenClip, Error>] = [:]
    private(set) var asked: [Utterance] = []

    func speak(_ utterance: Utterance) async throws -> SpokenClip {
        asked.append(utterance)
        return try await withCheckedThrowingContinuation { waiting[utterance] = $0 }
    }

    func answer(_ utterance: Utterance, with clip: SpokenClip) async {
        await untilAsked(utterance)
        waiting.removeValue(forKey: utterance)?.resume(returning: clip)
    }

    func answer(_ utterance: Utterance, with error: Error) async {
        await untilAsked(utterance)
        waiting.removeValue(forKey: utterance)?.resume(throwing: error)
    }

    func hangUp() {
        for (_, waiting) in waiting { waiting.resume(throwing: CancellationError()) }
        waiting.removeAll()
    }

    private func untilAsked(_ utterance: Utterance) async {
        for _ in 0..<1000 where waiting[utterance] == nil {
            await Task.yield()
        }
    }
}

@MainActor
private final class FakeSpeaker: Speaker {
    private(set) var played: [SpokenClip] = []
    private(set) var stops = 0
    var refuses = false
    private var finished: (() -> Void)?

    func play(_ clip: SpokenClip, finished: @escaping @MainActor () -> Void) throws {
        if refuses { throw VoiceError.unplayable }
        played.append(clip)
        self.finished = finished
    }

    func stop() {
        stops += 1
        finished = nil
    }

    func finish() {
        let finished = self.finished
        self.finished = nil
        finished?()
    }
}
