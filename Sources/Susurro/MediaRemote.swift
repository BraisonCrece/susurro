import Foundation

struct MediaRemote: MediaControls {
    private typealias SendCommand = @convention(c) (UInt32, CFDictionary?) -> Bool

    private enum Command: UInt32 {
        case play = 0
        case pause = 1
    }

    private static let sendCommand: SendCommand? = {
        guard let framework = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY),
              let symbol = dlsym(framework, "MRMediaRemoteSendCommand") else { return nil }
        return unsafeBitCast(symbol, to: SendCommand.self)
    }()

    func nowPlaying() async -> NowPlaying? {
        await NowPlaying.read()
    }

    func pause() {
        send(.pause)
    }

    func play() {
        send(.play)
    }

    private func send(_ command: Command) {
        _ = Self.sendCommand?(command.rawValue, nil)
    }
}
