import Foundation

struct DictationSession {
    enum State: Equatable {
        case idle
        case holding
        case handsFree
        case processing
        case failed(String)
    }

    enum Deadline: Equatable {
        case recordingCap
        case errorDisplay

        var duration: TimeInterval {
            switch self {
            // A forgotten latch must stop short of what Groq accepts (~25 MB ≈ 13 min of 16 kHz WAV).
            case .recordingCap: 300
            case .errorDisplay: 2.4
            }
        }
    }

    enum Event: Equatable {
        case press
        case microphoneStarted
        case microphoneFailed
        case latch
        case release
        case cancel
        case speechCaptured
        case nothingCaptured
        case finished
        case failed(String)
        case expired(Deadline, ticket: Int)
        case recall(String?)
    }

    enum Effect: Equatable {
        case startMicrophone
        case endGesture
        case stopRecording
        case discardRecording
        case paste(String)
        case present(State)
        case wake(Event, after: TimeInterval)
    }

    private(set) var state = State.idle
    private var ticket = 0

    mutating func handle(_ event: Event) -> [Effect] {
        switch (event, state) {
        case (.press, .idle), (.press, .failed):
            [.startMicrophone]
        case (.press, _), (.microphoneFailed, _):
            [.endGesture]
        case (.microphoneStarted, .idle), (.microphoneStarted, .failed):
            record()
        case (.latch, .holding):
            enter(.handsFree)
        case (.release, .holding), (.release, .handsFree):
            [.stopRecording]
        case (.cancel, .holding), (.cancel, .handsFree):
            [.discardRecording] + enter(.idle)
        case (.speechCaptured, .holding), (.speechCaptured, .handsFree):
            enter(.processing)
        case (.nothingCaptured, .holding), (.nothingCaptured, .handsFree):
            enter(.idle)
        case (.finished, .processing):
            enter(.idle)
        case (.failed(let reason), .processing):
            fail(because: reason)
        case (.recall(let text?), .idle), (.recall(let text?), .failed):
            [.paste(text)]
        case (.recall(nil), .idle), (.recall(nil), .failed):
            fail(because: "Aún no hay dictado")
        case (.expired(let deadline, let ticket), _) where ticket == self.ticket:
            expire(deadline)
        default:
            []
        }
    }

    private mutating func record() -> [Effect] {
        enter(.holding) + [arm(.recordingCap)]
    }

    private mutating func fail(because reason: String) -> [Effect] {
        enter(.failed(reason)) + [arm(.errorDisplay)]
    }

    private mutating func expire(_ deadline: Deadline) -> [Effect] {
        switch (deadline, state) {
        case (.recordingCap, .holding), (.recordingCap, .handsFree):
            [.endGesture, .stopRecording]
        case (.errorDisplay, .failed):
            enter(.idle)
        default:
            []
        }
    }

    private mutating func enter(_ next: State) -> [Effect] {
        state = next
        return [.present(next)]
    }

    private mutating func arm(_ deadline: Deadline) -> Effect {
        ticket += 1
        return .wake(.expired(deadline, ticket: ticket), after: deadline.duration)
    }
}
