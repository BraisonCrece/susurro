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
    private var isQuiet = false
    private var pausedApp: String?

    init(media: any MediaControls, isEnabled: @escaping () -> Bool) {
        self.media = media
        self.isEnabled = isEnabled
    }

    var isHolding: Bool {
        pausedApp != nil
    }

    /// Susurro listens or speaks: what plays pauses until the quiet ends.
    func quietStarted() async {
        take += 1
        isQuiet = true
        guard !isHolding, isEnabled() else { return }
        await pauseWhatPlays(during: take)
    }

    func quietEnded() async {
        isQuiet = false
        guard let pausedApp else { return }
        await resume(pausedApp, after: take)
    }

    private func pauseWhatPlays(during take: Int) async {
        guard let nowPlaying = await media.nowPlaying(), nowPlaying.isPlaying,
              isStillQuiet(during: take) else { return }
        media.pause()
        pausedApp = nowPlaying.bundleID
    }

    private func resume(_ app: String, after take: Int) async {
        let nowPlaying = await media.nowPlaying()
        guard isLatest(take), pausedApp == app else { return }
        pausedApp = nil
        if nowPlaying == .paused(app) { media.play() }
    }

    private func isStillQuiet(during take: Int) -> Bool {
        isQuiet && isLatest(take)
    }

    private func isLatest(_ take: Int) -> Bool {
        take == self.take
    }
}
