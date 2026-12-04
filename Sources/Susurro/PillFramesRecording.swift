#if DEBUG
import AppKit
import CoreMedia
import ScreenCaptureKit

extension PillFrames {
    static let screenRecordingDenied: Int32 = 77

    @MainActor
    final class Recording: NSObject, NSApplicationDelegate {
        private static let margin: CGFloat = 24
        private static let lift: CGFloat = 72
        private static let steadyVoice = Float(pow(10, -30.0 / 20))
        private let variant: PillDemo.Variant
        private let backdrop: PillDemo.Backdrop
        private let folder: URL
        private lazy var pill = variant.makePill(rhythm: .frozen)
        private var backdropWindow: NSWindow?
        private var pinnedOrigin: NSPoint?
        private var marks: [Mark] = []

        nonisolated init(variant: PillDemo.Variant, backdrop: PillDemo.Backdrop, folder: URL) {
            self.variant = variant
            self.backdrop = backdrop
            self.folder = folder
        }

        func applicationDidFinishLaunching(_ notification: Notification) {
            guard CGPreflightScreenCaptureAccess() else {
                return quit("Screen Recording is not allowed for this terminal", status: screenRecordingDenied)
            }
            Task { await record() }
        }

        private func record() async {
            do {
                let screen = NSScreen.screens[0]
                let region = captureRegion(of: placePillOverItsBackdrop(on: screen), on: screen.frame)
                let clock = Clock.startingNow()
                let recorder = try Recorder(savingInto: folder.appending(path: framesFolder), clock: clock)
                try await recorder.start(capturing: region, of: screen)
                try await playScript(on: clock)
                let frames = try await recorder.stop()
                try Mark.csv(marks).write(to: folder.appending(path: marksFile), atomically: true, encoding: .utf8)
                print("PILL-FRAMES frames=\(frames) marks=\(marks.count) folder=\(folder.path)")
                NSApp.terminate(nil)
            } catch {
                quit("\(error)", status: 1)
            }
        }

        private func placePillOverItsBackdrop(on screen: NSScreen) -> CGRect {
            let visible = screen.visibleFrame
            let size = pill.panel.frame.size
            let origin = NSPoint(x: (visible.midX - size.width / 2).rounded(), y: visible.minY + Self.lift)
            pill.panel.setFrameOrigin(origin)
            pinnedOrigin = origin
            NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pinPanel() }
            }
            backdropWindow = PillDemo.openBackdrop(backdrop, in: pill.panel.frame.insetBy(dx: -Self.margin, dy: -Self.margin))
            return pill.panel.frame
        }

        private func playScript(on clock: Clock) async throws {
            let start = ContinuousClock.now
            for cue in Script.cues {
                try await Task.sleep(until: start + .seconds(cue.at), clock: .continuous)
                perform(cue, on: clock)
            }
            try await Task.sleep(until: start + .seconds(Script.duration), clock: .continuous)
        }

        private func perform(_ cue: Cue, on clock: Clock) {
            marks.append(Mark(name: cue.mark, ms: clock.elapsed))
            switch cue.change {
            case .enter(let stage): pill.enter(stage)
            case .hide: pill.hide()
            }
            if cue.change.isListening { pill.update(level: Self.steadyVoice) }
            pinPanel()
        }

        /// A show postponed until a dissolve ends re-places the panel on its own, outside any cue:
        /// pin it over its backdrop whenever it moves, or the capture region loses it.
        private func pinPanel() {
            guard let pinnedOrigin, pill.panel.frame.origin != pinnedOrigin else { return }
            pill.panel.setFrameOrigin(pinnedOrigin)
        }

        private func quit(_ reason: String, status: Int32) {
            FileHandle.standardError.write(Data("pill-frames: \(reason)\n".utf8))
            exit(status)
        }
    }
}

extension PillFrames {
    final class Recorder: NSObject, SCStreamOutput {
        private let folder: URL
        private let clock: Clock
        private let sampling = DispatchQueue(label: "com.local.susurro.pill-frames.sampling")
        private let writing = DispatchQueue(label: "com.local.susurro.pill-frames.writing")
        private var stream: SCStream?
        private var scale = 2.0
        private var saved = 0
        private var failures: [String] = []

        init(savingInto folder: URL, clock: Clock) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            self.folder = folder
            self.clock = clock
        }

        func start(capturing region: CGRect, of screen: NSScreen) async throws {
            scale = screen.backingScaleFactor
            let filter = SCContentFilter(display: try await Self.display(showing: screen), excludingWindows: [])
            let stream = SCStream(filter: filter, configuration: Self.configuration(capturing: region, scale: scale), delegate: nil)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampling)
            try await stream.startCapture()
            self.stream = stream
        }

        func stop() async throws -> Int {
            try await stream?.stopCapture()
            sampling.sync {}
            writing.sync {}
            guard failures.isEmpty else { throw Failure(failures.joined(separator: "\n")) }
            return saved
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen, let frame = CompleteFrame(sampleBuffer) else { return }
            let file = folder.appending(path: FrameFile.name(at: clock.milliseconds(at: frame.displayTime)))
            writing.async { self.save(frame.image, to: file) }
        }

        private func save(_ image: CGImage, to file: URL) {
            do {
                try savePNG(image, to: file, scale: scale)
                saved += 1
            } catch {
                failures.append("\(error)")
            }
        }

        private static func display(showing screen: NSScreen) async throws -> SCDisplay {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            guard let display = content.displays.first(where: { $0.displayID == screenNumber }) else {
                throw Failure("ScreenCaptureKit offers no display for the pill's screen")
            }
            return display
        }

        private static func configuration(capturing region: CGRect, scale: Double) -> SCStreamConfiguration {
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = region
            configuration.width = Int(region.width * scale)
            configuration.height = Int(region.height * scale)
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            configuration.pixelFormat = kCVPixelFormatType_32BGRA
            configuration.colorSpaceName = CGColorSpace.sRGB
            configuration.showsCursor = false
            return configuration
        }
    }

    private struct CompleteFrame {
        let displayTime: UInt64
        let image: CGImage

        init?(_ sampleBuffer: CMSampleBuffer) {
            let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
            guard let info = (attachments as? [[SCStreamFrameInfo: Any]])?.first,
                  info[.status] as? Int == SCFrameStatus.complete.rawValue,
                  let displayTime = info[.displayTime] as? UInt64,
                  let pixels = sampleBuffer.imageBuffer,
                  let image = Self.copy(pixels)
            else { return nil }
            self.displayTime = displayTime
            self.image = image
        }

        private static func copy(_ pixels: CVPixelBuffer) -> CGImage? {
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pixels) else { return nil }
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixels)
            let height = CVPixelBufferGetHeight(pixels)
            return PillFrames.image(fromBGRA: Data(bytes: base, count: bytesPerRow * height),
                         width: CVPixelBufferGetWidth(pixels), height: height, bytesPerRow: bytesPerRow)
        }
    }
}
#endif
