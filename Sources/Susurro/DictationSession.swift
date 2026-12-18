import Foundation

enum SessionMode: Equatable {
    case dictation
    case command
    /// A command spoken over the open answer card: a question about the same selection.
    case followUp
}

struct DictationSession {
    enum State: Equatable {
        case idle
        case holding(SessionMode)
        case handsFree(SessionMode)
        case processing(SessionMode)
        case failed(String)
        /// A Command Mode action completed cleanly; auto-dismisses after a brief confirmation.
        case confirmed(String)
        /// The answer card is open, at rest or still streaming its answer.
        case answering

        var isListening: Bool {
            switch self {
            case .holding, .handsFree: true
            case .idle, .processing, .failed, .confirmed, .answering: false
            }
        }

        /// Listening, or waiting for what a command answers, which may be a voice.
        var wantsQuiet: Bool {
            switch self {
            case .holding, .handsFree, .processing(.command), .processing(.followUp): true
            case .idle, .processing(.dictation), .failed, .confirmed, .answering: false
            }
        }
    }

    enum Deadline: Equatable {
        case recordingCap
        case errorDisplay
        case confirmationDisplay

        var duration: TimeInterval {
            switch self {
            // A forgotten latch must stop short of what Groq accepts (~25 MB ≈ 13 min of 16 kHz WAV).
            case .recordingCap: 300
            case .errorDisplay: 2.4
            case .confirmationDisplay: 2.6
            }
        }
    }

    enum Event: Equatable {
        case press(SessionMode)
        case microphoneStarted(SessionMode)
        case microphoneFailed
        case latch
        case release
        case cancel
        case speechCaptured
        case nothingCaptured
        case reject(String)
        case finished
        case failed(String)
        case confirmed(String)
        case expired(Deadline, ticket: Int)
        case recall(String?)
        case answerOpened
        /// × , Esc or ⌘W closed the card.
        case answerClosed
    }

    enum Effect: Equatable {
        case startMicrophone(SessionMode)
        case endGesture
        case stopRecording(SessionMode)
        case discardRecording
        case paste(String)
        case present(State)
        case wake(Event, after: TimeInterval)
        /// Stop whatever still streams into the card and forget its questions.
        case closeAnswer
    }

    private(set) var state = State.idle
    private var ticket = 0

    mutating func handle(_ event: Event) -> [Effect] {
        switch (event, state) {
        case (.press(let mode), .idle), (.press(let mode), .failed), (.press(let mode), .confirmed):
            [.startMicrophone(mode)]
        case (.press(.command), .answering):
            [.startMicrophone(.followUp)]
        case (.press(.dictation), .answering):
            [.startMicrophone(.dictation)]
        case (.press, _), (.microphoneFailed, _):
            [.endGesture]
        case (.microphoneStarted(let mode), .idle), (.microphoneStarted(let mode), .failed),
             (.microphoneStarted(let mode), .confirmed):
            record(mode)
        case (.microphoneStarted(.followUp), .answering):
            record(.followUp)
        case (.microphoneStarted(.dictation), .answering):
            [.closeAnswer] + record(.dictation)
        case (.cancel, .holding(.followUp)), (.cancel, .handsFree(.followUp)):
            [.discardRecording] + enter(.answering)
        case (.nothingCaptured, .holding(.followUp)), (.nothingCaptured, .handsFree(.followUp)),
             (.finished, .processing(.followUp)), (.failed, .processing(.followUp)):
            // The card stays open: a failed follow-up shows its reason in it.
            enter(.answering)
        case (.confirmed(let summary), .processing(.followUp)):
            [.closeAnswer] + confirm(summary)
        case (.answerOpened, .processing(.command)), (.answerOpened, .processing(.followUp)):
            enter(.answering)
        case (.answerClosed, .holding(.followUp)), (.answerClosed, .handsFree(.followUp)):
            [.endGesture, .discardRecording, .closeAnswer] + enter(.idle)
        case (.answerClosed, .answering), (.answerClosed, .processing(.followUp)):
            [.closeAnswer] + enter(.idle)
        case (.latch, .holding(let mode)):
            enter(.handsFree(mode))
        case (.release, .holding(let mode)), (.release, .handsFree(let mode)):
            [.stopRecording(mode)]
        case (.cancel, .holding), (.cancel, .handsFree):
            [.discardRecording] + enter(.idle)
        case (.speechCaptured, .holding(let mode)), (.speechCaptured, .handsFree(let mode)):
            enter(.processing(mode))
        case (.nothingCaptured, .holding), (.nothingCaptured, .handsFree):
            enter(.idle)
        case (.reject(let reason), .idle), (.reject(let reason), .failed), (.reject(let reason), .confirmed),
             (.reject(let reason), .holding), (.reject(let reason), .handsFree):
            [.endGesture] + fail(because: reason)
        case (.finished, .processing):
            enter(.idle)
        case (.failed(let reason), .processing):
            fail(because: reason)
        case (.confirmed(let summary), .processing):
            confirm(summary)
        case (.recall(let text?), .idle), (.recall(let text?), .failed), (.recall(let text?), .confirmed):
            [.paste(text)]
        case (.recall(nil), .idle), (.recall(nil), .failed), (.recall(nil), .confirmed):
            fail(because: "Aún no hay dictado")
        case (.expired(let deadline, let ticket), _) where ticket == self.ticket:
            expire(deadline)
        default:
            []
        }
    }

    private mutating func record(_ mode: SessionMode) -> [Effect] {
        enter(.holding(mode)) + [arm(.recordingCap)]
    }

    private mutating func fail(because reason: String) -> [Effect] {
        enter(.failed(reason)) + [arm(.errorDisplay)]
    }

    private mutating func confirm(_ summary: String) -> [Effect] {
        enter(.confirmed(summary)) + [arm(.confirmationDisplay)]
    }

    private mutating func expire(_ deadline: Deadline) -> [Effect] {
        switch (deadline, state) {
        case (.recordingCap, .holding(let mode)), (.recordingCap, .handsFree(let mode)):
            [.endGesture, .stopRecording(mode)]
        case (.errorDisplay, .failed), (.confirmationDisplay, .confirmed):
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
