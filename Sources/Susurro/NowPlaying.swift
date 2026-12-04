import Foundation

struct NowPlaying: Equatable, Decodable {
    let bundleID: String
    let isPlaying: Bool

    static func paused(_ bundleID: String) -> NowPlaying {
        NowPlaying(bundleID: bundleID, isPlaying: false)
    }
}

extension NowPlaying {
    init?(scriptOutput: Data) {
        guard let answer = try? JSONDecoder().decode(Self.self, from: scriptOutput),
              !answer.bundleID.isEmpty else { return nil }
        self = answer
    }

    static func read() async -> NowPlaying? {
        await withCheckedContinuation { reply in
            let output = Pipe()
            let osascript = Self.osascript(printingTo: output)
            osascript.terminationHandler = { reply.resume(returning: answer(of: $0, printedTo: output)) }
            do {
                try osascript.run()
                terminate(osascript, ifStillRunningAfter: timeout)
            } catch {
                reply.resume(returning: nil)
            }
        }
    }

    private static let timeout: TimeInterval = 1

    private static func osascript(printingTo output: Pipe) -> Process {
        let osascript = Process()
        osascript.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        osascript.arguments = ["-l", "JavaScript", "-e", script]
        osascript.standardOutput = output
        osascript.standardError = FileHandle.nullDevice
        return osascript
    }

    private static func answer(of osascript: Process, printedTo output: Pipe) -> NowPlaying? {
        guard osascript.terminationStatus == 0 else { return nil }
        return NowPlaying(scriptOutput: output.fileHandleForReading.readDataToEndOfFile())
    }

    private static func terminate(_ osascript: Process, ifStillRunningAfter timeout: TimeInterval) {
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if osascript.isRunning { osascript.terminate() }
        }
    }

    // Since macOS 15.4 MediaRemote answers Now Playing reads only to Apple-signed processes such as osascript.
    private static let script = """
    function run() {
      $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework').load;
      const request = $.NSClassFromString('MRNowPlayingRequest');
      const client = request.localNowPlayingPlayerPath.client;
      return JSON.stringify({ isPlaying: request.localIsPlaying, bundleID: ObjC.unwrap(client.bundleIdentifier) });
    }
    """
}
