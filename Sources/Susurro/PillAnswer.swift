import AppKit
import Observation

/// What the answer card shows. The pill sizes the card from it and the card's views read it.
@Observable
final class PillAnswer {
    enum Header: Equatable {
        /// The question that was asked, with copy and close beside it.
        case asked
        /// A follow-up question is being recorded.
        case listening
        /// A follow-up question is on its way to an answer.
        case thinking
    }

    private(set) var instruction = ""
    private(set) var header = Header.asked
    private(set) var failure: String?
    private(set) var isComplete = false
    private(set) var isCopied = false
    /// Counts the questions: each starts a new answer, and the previous one leaves the card.
    private(set) var generation = 0
    /// The words that arrive while the previous answer leaves wait for it to be gone.
    private(set) var isHolding = false
    private var markdown = ""
    @ObservationIgnored private var held = ""
    private var copies = 0

    var text: String { AnswerMarkdown.text(of: markdown) }
    /// While a follow-up is asked, the previous answer steps back.
    var isQuiet: Bool { header != .asked }
    var canCopy: Bool { !text.isEmpty }

    func ask(_ instruction: String, holdingUntilTheOldAnswerLeaves holds: Bool = false) {
        generation += 1
        self.instruction = instruction
        markdown = ""
        held = ""
        isHolding = holds
        header = .asked
        failure = nil
        isComplete = false
    }

    func append(_ chunk: String) {
        if isHolding {
            held += chunk
        } else {
            markdown += chunk
        }
    }

    /// Shows the held words. Only the latest question's release counts.
    @discardableResult
    func release(_ generation: Int) -> Bool {
        guard generation == self.generation, isHolding else { return false }
        isHolding = false
        markdown += held
        held = ""
        return true
    }

    func complete() {
        isComplete = true
    }

    func fail(_ reason: String) {
        failure = reason
        isComplete = true
    }

    func listen() {
        header = .listening
    }

    func think() {
        header = .thinking
    }

    func stopListening() {
        header = .asked
    }

    /// Returns the copy's ticket: only clearing the latest copy takes the checkmark away.
    @discardableResult
    func markCopied() -> Int {
        copies += 1
        isCopied = true
        return copies
    }

    func clearCopied(_ copy: Int) {
        guard copy == copies else { return }
        isCopied = false
    }

    func copyAll(to pasteboard: NSPasteboard = .general) {
        pasteboard.handOver(AnswerMarkdown.plainText(markdown), html: AnswerMarkdown.html(markdown))
    }
}
