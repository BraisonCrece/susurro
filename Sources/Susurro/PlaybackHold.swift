import Foundation

@MainActor
protocol MediaControls {
    func nowPlaying() async -> NowPlaying?
    func pause()
    func play()
}

@MainActor
final class PlaybackHold {
    private let media: any MediaControls
    private let isEnabled: () -> Bool
    private var take = 0
    private var isListening = false
    private var pausedApp: String?

    init(media: any MediaControls, isEnabled: @escaping () -> Bool) {
        self.media = media
        self.isEnabled = isEnabled
    }

    var isHolding: Bool {
        pausedApp != nil
    }

    func listeningStarted() async {
        take += 1
        isListening = true
        guard !isHolding, isEnabled() else { return }
        await pauseWhatPlays(during: take)
    }

    func listeningEnded() async {
        isListening = false
        guard let pausedApp else { return }
        await resume(pausedApp, after: take)
    }

    private func pauseWhatPlays(during take: Int) async {
        guard let nowPlaying = await media.nowPlaying(), nowPlaying.isPlaying,
              isStillListening(to: take) else { return }
        media.pause()
        pausedApp = nowPlaying.bundleID
    }

    private func resume(_ app: String, after take: Int) async {
        let nowPlaying = await media.nowPlaying()
        guard isLatest(take), pausedApp == app else { return }
        pausedApp = nil
        if nowPlaying == .paused(app) { media.play() }
    }

    private func isStillListening(to take: Int) -> Bool {
        isListening && isLatest(take)
    }

    private func isLatest(_ take: Int) -> Bool {
        take == self.take
    }
}
