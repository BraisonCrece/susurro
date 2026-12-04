import XCTest
@testable import Susurro

@MainActor
final class PlaybackHoldTests: XCTestCase {
    private let spotify = "com.spotify.client"
    private let browser = "company.thebrowser.dia"
    private var enabled = true
    private lazy var media = FakeMedia()
    private lazy var hold = PlaybackHold(media: media) { [unowned self] in enabled }

    func testWhatPlaysPausesWhileListeningAndResumesWhenListeningEnds() async {
        media.current = .playing(spotify)
        await hold.listeningStarted()
        XCTAssertEqual(media.commands, [.pause])
        XCTAssertEqual(media.current, .paused(spotify))
        await hold.listeningEnded()
        XCTAssertEqual(media.commands, [.pause, .play])
        XCTAssertEqual(media.current, .playing(spotify))
        XCTAssertFalse(hold.isHolding)
    }

    func testWhatWasAlreadyPausedStaysPaused() async {
        media.current = .paused(spotify)
        await hold.listeningStarted()
        await hold.listeningEnded()
        XCTAssertEqual(media.commands, [])
        XCTAssertEqual(media.current, .paused(spotify))
    }

    func testAFailedReadNeitherPausesNorPlays() async {
        media.current = nil
        await hold.listeningStarted()
        await hold.listeningEnded()
        XCTAssertEqual(media.commands, [])
    }

    func testAFailedReadAtTheEndLetsGoWithoutPlaying() async {
        media.current = .playing(spotify)
        await hold.listeningStarted()
        media.current = nil
        await hold.listeningEnded()
        XCTAssertEqual(media.commands, [.pause])
        XCTAssertFalse(hold.isHolding)
    }

    func testATakeThatEndsBeforeTheReadAnswersPausesNothing() async {
        media.current = .playing(spotify)
        media.answersLater = true
        let started = Task { await hold.listeningStarted() }
        await media.untilAsked()
        await settle(Task { await hold.listeningEnded() })
        media.answer()
        await settle(started)
        XCTAssertEqual(media.commands, [])
        XCTAssertFalse(hold.isHolding)
    }

    func testOnlyTheAppItPausedIsPlayedAgain() async {
        media.current = .playing(spotify)
        await hold.listeningStarted()
        media.current = .paused(browser)
        await hold.listeningEnded()
        XCTAssertEqual(media.commands, [.pause])
        XCTAssertEqual(media.current, .paused(browser))
    }

    func testWhatIsPlayingAgainByTheEndIsLeftAlone() async {
        media.current = .playing(spotify)
        await hold.listeningStarted()
        media.current = .playing(spotify)
        await hold.listeningEnded()
        XCTAssertEqual(media.commands, [.pause])
        XCTAssertFalse(hold.isHolding)
    }

    func testATakeStartedBeforeTheResumeKeepsThePauseUntilItEnds() async {
        media.current = .playing(spotify)
        await hold.listeningStarted()
        media.answersLater = true
        let ended = Task { await hold.listeningEnded() }
        await media.untilAsked()
        await settle(Task { await hold.listeningStarted() })
        media.answer()
        await settle(ended)
        XCTAssertEqual(media.commands, [.pause])
        XCTAssertTrue(hold.isHolding)

        media.answersLater = false
        await hold.listeningEnded()
        XCTAssertEqual(media.commands, [.pause, .play])
        XCTAssertEqual(media.reads, 3)
    }

    func testAQuickRetakePausesOnceAndResumesOnce() async {
        media.current = .playing(spotify)
        media.answersLater = true
        let first = Task { await hold.listeningStarted() }
        await media.untilAsked()
        await settle(Task { await hold.listeningEnded() })
        let second = Task { await hold.listeningStarted() }
        await media.untilAsked(times: 2)
        media.answer()
        await settle(first, second)
        XCTAssertEqual(media.commands, [.pause])

        media.answersLater = false
        await hold.listeningEnded()
        XCTAssertEqual(media.commands, [.pause, .play])
    }

    func testTurnedOffItNeitherReadsNorCommands() async {
        enabled = false
        media.current = .playing(spotify)
        await hold.listeningStarted()
        await hold.listeningEnded()
        XCTAssertEqual(media.reads, 0)
        XCTAssertEqual(media.commands, [])
    }

    func testTurningItOffMidTakeStillResumesWhatItPaused() async {
        media.current = .playing(spotify)
        await hold.listeningStarted()
        enabled = false
        await hold.listeningEnded()
        XCTAssertEqual(media.commands, [.pause, .play])
    }

    private func settle(_ steps: Task<Void, Never>...) async {
        let settled = expectation(description: "every step settled")
        Task {
            for step in steps { await step.value }
            settled.fulfill()
        }
        await fulfillment(of: [settled], timeout: 1)
    }
}

final class NowPlayingTests: XCTestCase {
    func testTheScriptsAnswerNamesThePlayingApp() {
        let answer = Data(#"{"isPlaying":true,"bundleID":"com.spotify.client"}"#.utf8)
        XCTAssertEqual(NowPlaying(scriptOutput: answer), .playing("com.spotify.client"))
    }

    func testAnAnswerWithoutAnAppIsUnknown() {
        XCTAssertNil(NowPlaying(scriptOutput: Data(#"{"isPlaying":true}"#.utf8)))
        XCTAssertNil(NowPlaying(scriptOutput: Data(#"{"isPlaying":true,"bundleID":""}"#.utf8)))
        XCTAssertNil(NowPlaying(scriptOutput: Data("execution error: TypeError".utf8)))
        XCTAssertNil(NowPlaying(scriptOutput: Data()))
    }
}

final class PauseMediaSettingTests: ScratchHomeTestCase {
    func testItIsOnByDefaultAndNeverWrittenToTheFile() throws {
        XCTAssertTrue(Config.load().pauseMediaWhileListening)
        try Config.load().save()
        let saved = try String(contentsOf: Config.configURL, encoding: .utf8)
        XCTAssertFalse(saved.contains("pauseMediaWhileListening"))
    }

    func testTurningItOffSurvivesARestart() throws {
        var config = Config.load()
        config.pauseMediaWhileListening = false
        try config.save()
        XCTAssertFalse(Config.load().pauseMediaWhileListening)
    }
}

@MainActor
private final class FakeMedia: MediaControls {
    enum Command: Equatable {
        case pause
        case play
    }

    var current: NowPlaying?
    var answersLater = false
    private(set) var commands: [Command] = []
    private(set) var reads = 0
    private var unanswered: [CheckedContinuation<NowPlaying?, Never>] = []

    func nowPlaying() async -> NowPlaying? {
        reads += 1
        guard answersLater else { return current }
        return await withCheckedContinuation { unanswered.append($0) }
    }

    func untilAsked(times: Int = 1, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<1_000 {
            if unanswered.count >= times { return }
            await Task.yield()
        }
        XCTFail("asked \(unanswered.count) of \(times) times", file: file, line: line)
    }

    func answer() {
        let reads = unanswered
        unanswered = []
        reads.forEach { $0.resume(returning: current) }
    }

    func pause() {
        commands.append(.pause)
        current = current.map { .paused($0.bundleID) }
    }

    func play() {
        commands.append(.play)
        current = current.map { .playing($0.bundleID) }
    }
}

private extension NowPlaying {
    static func playing(_ bundleID: String) -> NowPlaying {
        NowPlaying(bundleID: bundleID, isPlaying: true)
    }
}
