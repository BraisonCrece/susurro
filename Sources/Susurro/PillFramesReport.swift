#if DEBUG
import CoreGraphics
import CoreText
import Foundation

extension PillFrames {
    struct Report {
        private static let flag = "--pill-frames-report"
        private let folder: URL

        static func requested(by arguments: [String]) -> Report? {
            guard let flag = arguments.firstIndex(of: flag) else { return nil }
            guard let path = arguments.dropFirst(flag + 1).first else {
                FileHandle.standardError.write(Data("usage: Susurro \(Self.flag) <recording folder>\n".utf8))
                exit(64)
            }
            return Report(folder: URL(fileURLWithPath: path))
        }

        private init(folder: URL) {
            self.folder = folder
        }

        func run() -> Int32 {
            do {
                return try write() ? 0 : 1
            } catch {
                FileHandle.standardError.write(Data("pill-frames: \(error)\n".utf8))
                return 1
            }
        }

        private func write() throws -> Bool {
            let frameTimes = try recordedFrameTimes()
            let marks = Mark.parse(csv: try String(contentsOf: folder.appending(path: marksFile), encoding: .utf8))
            let reference = try backdropFrame(among: frameTimes, before: marks)
            let measurements = try measure(frameTimes, against: reference)
            let settled = measurements.filter { $0.ms >= reference }
            let transitions = marks.map { Transition(mark: $0, frameTimes: $0.frames(in: frameTimes)) }
            let summary = Summary(reference: reference, frameTimes: frameTimes, marks: marks,
                                  transitions: transitions, findings: findings(in: settled)).text
            try save(Measurement.csv(measurements), as: "metrics.csv")
            try save(summary, as: "report.txt")
            try save(videoTimeline(of: frameTimes), as: "run.ffconcat")
            try transitions.forEach(drawSheet)
            print(summary, terminator: "")
            return transitions.allSatisfy(\.hasEnoughFrames)
        }

        private func recordedFrameTimes() throws -> [Int] {
            try FileManager.default.contentsOfDirectory(atPath: framesDirectory.path)
                .compactMap(FrameFile.milliseconds(of:))
                .sorted()
        }

        private func backdropFrame(among frameTimes: [Int], before marks: [Mark]) throws -> Int {
            guard let firstMark = marks.first, let reference = frameTimes.last(where: { $0 < firstMark.ms }) else {
                throw Failure("no frame of the bare backdrop before the first mark")
            }
            return reference
        }

        private func measure(_ frameTimes: [Int], against reference: Int) throws -> [Measurement] {
            let backdrop = try Bitmap(contentsOf: frameFile(at: reference))
            return try frameTimes.map { ms in
                let frame = try Bitmap(contentsOf: frameFile(at: ms))
                guard frame.rgba.count == backdrop.rgba.count else { throw Failure("frame \(ms) differs in size from the backdrop") }
                return Measurement(ms: ms, box: frame.boxOfChanges(since: backdrop), strength: frame.strengthOfChanges(since: backdrop))
            }
        }

        private func drawSheet(for transition: Transition) throws {
            let frames = try transition.frameTimes.map { try loadPNG(frameFile(at: $0)).image }
            guard let sheet = ContactSheet(frames: frames, captions: transition.captions).image else {
                throw Failure("cannot draw the contact sheet of \(transition.mark.name)")
            }
            let sheets = folder.appending(path: "sheets")
            try FileManager.default.createDirectory(at: sheets, withIntermediateDirectories: true)
            try savePNG(sheet, to: sheets.appending(path: "\(transition.mark.name).png"), scale: 1)
        }

        private var framesDirectory: URL { folder.appending(path: framesFolder) }

        private func frameFile(at ms: Int) -> URL {
            framesDirectory.appending(path: FrameFile.name(at: ms))
        }

        private func save(_ text: String, as name: String) throws {
            try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        }
    }

    private struct Transition {
        let mark: Mark
        let frameTimes: [Int]

        var framesAfterMark: [Int] { frameTimes.filter { $0 >= mark.ms } }
        var hasEnoughFrames: Bool { framesAfterMark.count >= fewestFramesPerTransition }
        var captions: [String] { frameTimes.map { String(format: "%+d ms", $0 - mark.ms) } }
    }

    private struct Summary {
        let reference: Int
        let frameTimes: [Int]
        let marks: [Mark]
        let transitions: [Transition]
        let findings: [Finding]

        var text: String {
            (overview + [""] + transitionSection + [""] + findingSection).map { $0 + "\n" }.joined()
        }

        private var overview: [String] {
            ["\(frameTimes.count) frames, reference \(FrameFile.name(at: reference)), \(Self.describe(Cadence(frameTimes: frameTimes)))"]
        }

        private var transitionSection: [String] {
            ["Transitions (frames from each mark to +\(transitionSpan) ms):"] + transitions.map(Self.line(for:))
        }

        private var findingSection: [String] {
            ["Suspicious frames (box of changes against the bare backdrop, tolerance \(jumpTolerance) pt):"]
                + (findings.isEmpty ? ["  none"] : findings.map(line(for:)))
        }

        private static func line(for transition: Transition) -> String {
            let frames = transition.framesAfterMark
            let name = transition.mark.name.padding(toLength: 26, withPad: " ", startingAt: 0)
            let verdict = transition.hasEnoughFrames ? "" : "  TOO FEW FRAMES (expected at least \(fewestFramesPerTransition))"
            return "  \(name)\(String(format: "%3d", frames.count)) frames, \(describe(Cadence(frameTimes: frames)))\(verdict)"
        }

        private func line(for finding: Finding) -> String {
            let moment = Mark.current(at: finding.ms, in: marks).map { "\($0.name) +\(finding.ms - $0.ms) ms" } ?? "before the first mark"
            return "  \(String(format: "%6d", finding.ms)) ms  \(moment): \(finding.note)"
        }

        private static func describe(_ cadence: Cadence?) -> String {
            guard let cadence else { return "no frame interval" }
            return "frame interval median \(String(format: "%.1f", cadence.median)) ms, longest gap \(cadence.longestGap) ms"
        }
    }

    private struct ContactSheet {
        private static let columns = 6
        private static let gutter = 8
        private static let captionHeight = 36
        private static let captionFont = CTFontCreateWithName("Menlo" as CFString, 22, nil)
        let frames: [CGImage]
        let captions: [String]

        var image: CGImage? {
            guard let tile = frames.first.map({ (width: $0.width, height: $0.height + Self.captionHeight) }) else { return nil }
            let rows = (frames.count + Self.columns - 1) / Self.columns
            let width = Self.gutter + Self.columns * (tile.width + Self.gutter)
            let height = Self.gutter + rows * (tile.height + Self.gutter)
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.setFillColor(CGColor(gray: 0.15, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            for (index, (frame, caption)) in zip(frames, captions).enumerated() {
                let left = Self.gutter + (index % Self.columns) * (tile.width + Self.gutter)
                let bottom = height - (Self.gutter + index / Self.columns * (tile.height + Self.gutter)) - tile.height
                context.draw(frame, in: CGRect(x: left, y: bottom + Self.captionHeight, width: frame.width, height: frame.height))
                Self.write(caption, at: CGPoint(x: left + 6, y: bottom + 10), in: context)
            }
            return context.makeImage()
        }

        private static func write(_ caption: String, at point: CGPoint, in context: CGContext) {
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): captionFont,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            ]
            context.textPosition = point
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: caption, attributes: attributes)), context)
        }
    }
}
#endif
