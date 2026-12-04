#if DEBUG
import CoreGraphics
import Foundation

enum PillFrames {
    static let transitionSpan = 700
    static let fewestFramesPerTransition = 8
    static let framesFolder = "frames"
    static let marksFile = "marks.csv"
    private static let lastFrameHold = 17

    static func captureRegion(of frame: CGRect, on screen: CGRect) -> CGRect {
        CGRect(x: frame.minX - screen.minX, y: screen.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    static func videoTimeline(of frameTimes: [Int]) -> String {
        let durations = zip(frameTimes, frameTimes.dropFirst()).map { $1 - $0 } + [lastFrameHold]
        let holds = zip(frameTimes, durations).map { ms, duration in
            "file '\(framesFolder)/\(FrameFile.name(at: ms))'\nduration \(seconds(duration))\n"
        }
        return "ffconcat version 1.0\n" + holds.joined()
    }

    private static func seconds(_ milliseconds: Int) -> String {
        String(format: "%.3f", Double(milliseconds) / 1_000)
    }
}

extension PillFrames {
    enum Change: Equatable {
        case enter(PillDemo.Stage)
        case hide

        var isListening: Bool { self == .enter(.hold) || self == .enter(.handsFree) || self == .enter(.askAgain) }
    }

    struct Cue: Equatable {
        let mark: String
        let change: Change
        let at: TimeInterval
    }

    enum Script {
        private struct Step {
            let transition: String
            let change: Change
            var dwell: TimeInterval = settle
        }

        private static let leadIn: TimeInterval = 0.5
        private static let settle: TimeInterval = 1
        private static let interruption: TimeInterval = 0.12
        private static let leavingInterruption: TimeInterval = 0.14
        private static let dissolvingInterruption: TimeInterval = 0.3
        private static let openingInterruption: TimeInterval = 0.2
        private static let streaming: TimeInterval = 1.6
        private static let longStreaming: TimeInterval = 2.6

        private static let steps = [
            Step(transition: "appear-hold", change: .enter(.hold)),
            Step(transition: "hold-hands-free", change: .enter(.handsFree)),
            Step(transition: "hands-free-processing", change: .enter(.processing)),
            Step(transition: "processing-error", change: .enter(.error)),
            Step(transition: "error-hide", change: .hide),
            Step(transition: "appear-hold", change: .enter(.hold)),
            Step(transition: "hold-processing", change: .enter(.processing)),
            Step(transition: "processing-hide", change: .hide),
            Step(transition: "appear-hold", change: .enter(.hold)),
            Step(transition: "hold-cancel", change: .enter(.cancel)),
            Step(transition: "appear-hold", change: .enter(.hold)),
            Step(transition: "hold-processing", change: .enter(.processing), dwell: interruption),
            Step(transition: "processing-hold", change: .enter(.hold)),
            Step(transition: "hold-cancel", change: .enter(.cancel), dwell: leavingInterruption),
            Step(transition: "appear-hold", change: .enter(.hold)),
            Step(transition: "hold-cancel", change: .enter(.cancel), dwell: dissolvingInterruption),
            Step(transition: "appear-hold", change: .enter(.hold)),
            Step(transition: "hold-processing", change: .enter(.processing)),
            Step(transition: "processing-error", change: .enter(.error)),
            Step(transition: "error-hold", change: .enter(.hold)),
            Step(transition: "hold-hide", change: .hide),
            Step(transition: "appear-processing", change: .enter(.processing)),
            Step(transition: "processing-answer", change: .enter(.answer), dwell: streaming),
            Step(transition: "answer-ask-again", change: .enter(.askAgain)),
            Step(transition: "ask-again-think-again", change: .enter(.thinkAgain)),
            Step(transition: "think-again-answer-again", change: .enter(.answerAgain), dwell: streaming),
            Step(transition: "answer-again-long-answer", change: .enter(.longAnswer), dwell: longStreaming),
            Step(transition: "long-answer-close-answer", change: .enter(.closeAnswer)),
            Step(transition: "appear-processing", change: .enter(.processing)),
            Step(transition: "processing-answer", change: .enter(.answer), dwell: openingInterruption),
            Step(transition: "answer-close-answer", change: .enter(.closeAnswer)),
        ]

        static let cues: [Cue] = steps.indices.map { index in
            let step = steps[index]
            let at = leadIn + steps[..<index].map(\.dwell).reduce(0, +)
            return Cue(mark: String(format: "%02d-", index + 1) + step.transition, change: step.change, at: at)
        }

        static let duration = leadIn + steps.map(\.dwell).reduce(0, +)
    }
}

extension PillFrames {
    struct Clock {
        let origin: UInt64
        let nanosecondsPerTick: Double

        static func startingNow() -> Clock {
            var timebase = mach_timebase_info_data_t()
            mach_timebase_info(&timebase)
            return Clock(origin: mach_absolute_time(), nanosecondsPerTick: Double(timebase.numer) / Double(timebase.denom))
        }

        var elapsed: Int { milliseconds(at: mach_absolute_time()) }

        func milliseconds(at hostTime: UInt64) -> Int {
            let ticks = Double(Int64(bitPattern: hostTime &- origin))
            return Int((ticks * nanosecondsPerTick / 1_000_000).rounded())
        }
    }

    enum FrameFile {
        static func name(at milliseconds: Int) -> String {
            String(format: "%06d.png", milliseconds)
        }

        static func milliseconds(of name: String) -> Int? {
            guard name.hasSuffix(".png") else { return nil }
            return Int(name.dropLast(".png".count))
        }
    }
}

extension PillFrames {
    struct Mark: Equatable {
        let name: String
        let ms: Int

        func frames(in frameTimes: [Int]) -> [Int] {
            let lastBefore = frameTimes.last { $0 < ms }
            let span = frameTimes.filter { (ms...ms + transitionSpan).contains($0) }
            return (lastBefore.map { [$0] } ?? []) + span
        }

        static func current(at ms: Int, in marks: [Mark]) -> Mark? {
            marks.last { $0.ms <= ms }
        }

        static func csv(_ marks: [Mark]) -> String {
            (["mark,ms"] + marks.map { "\($0.name),\($0.ms)" }).map { $0 + "\n" }.joined()
        }

        static func parse(csv: String) -> [Mark] {
            csv.split(separator: "\n").dropFirst().compactMap { row in
                let fields = row.split(separator: ",")
                guard fields.count == 2, let ms = Int(fields[1]) else { return nil }
                return Mark(name: String(fields[0]), ms: ms)
            }
        }
    }

    struct Cadence: Equatable {
        let median: Double
        let longestGap: Int

        init?(frameTimes: [Int]) {
            let gaps = zip(frameTimes, frameTimes.dropFirst()).map { $1 - $0 }.sorted()
            guard let longest = gaps.last else { return nil }
            let middle = gaps.count / 2
            median = gaps.count.isMultiple(of: 2) ? Double(gaps[middle - 1] + gaps[middle]) / 2 : Double(gaps[middle])
            longestGap = longest
        }
    }
}
#endif
