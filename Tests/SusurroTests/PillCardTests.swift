import XCTest
@testable import Susurro

final class PillCardLayoutTests: XCTestCase {
    func testTheCardGrowsUpFromThePillsBaseCenteredInThePanel() {
        let size = card(measuring: CGSize(width: 120, height: 20))
        let frame = PillLayout(scale: 2).geometry(of: .answering(size)).voice
        let pill = PillLayout(scale: 2).geometry(of: .processing).voice
        XCTAssertEqual(frame, CGRect(x: 130, y: 324, width: 260, height: 76))
        XCTAssertEqual(frame.maxY, pill.maxY)
        XCTAssertEqual(frame.midX, PillLayout.panel.midX)
    }

    func testTheCardIsAsWideAsItsLongestLineBetween260And440Points() {
        let widths: [CGFloat] = [0, 100, 227.3, 228.1, 300.3, 408]
        XCTAssertEqual(widths.map { card(measuring: CGSize(width: $0, height: 20)).width }, [260, 260, 260, 262, 334, 440])
    }

    func testTheCardIsAsTallAsItsTextUpTo360PointsWithAtLeastOneLine() {
        let heights: [CGFloat] = [0, 20, 48, 300, 304, 1_000]
        XCTAssertEqual(heights.map { card(measuring: CGSize(width: 100, height: $0)).height }, [76, 76, 104, 356, 360, 360])
    }

    func testAFailureLineAddsTwentyEightPointsUnderTheTextWithinTheSameCeiling() {
        let layout = PillLayout(scale: 2, measuringAnswer: { _, _ in CGSize(width: 100, height: 20) })
        XCTAssertEqual(layout.cardSize(answer: "Hola", showingFailure: true).height, 104)
        let tall = PillLayout(scale: 2, measuringAnswer: { _, _ in CGSize(width: 100, height: 400) })
        XCTAssertEqual(tall.cardSize(answer: "Hola", showingFailure: true).height, 360)
    }

    func testTheAnswerIsMeasuredInTheWidestTextColumnInsideTheCardsSides() {
        var asked: [(String, CGFloat)] = []
        let layout = PillLayout(scale: 2, measuringAnswer: { text, width in
            asked.append((text, width))
            return .zero
        })
        _ = layout.cardSize(answer: "**Hola**", showingFailure: false)
        XCTAssertEqual(asked.map(\.0), ["**Hola**"])
        XCTAssertEqual(asked.map(\.1), [408])
        XCTAssertEqual(PillLayout.answerTextWidth, 440 - 2 * PillLayout.cardSide)
    }

    func testTheLargestCardAndItsShadowFitInThePanel() {
        let largest = PillLayout(scale: 2).geometry(of: .answering(CGSize(width: 440, height: 360))).voice
        XCTAssertTrue(PillLayout.panel.insetBy(dx: 32, dy: 32).contains(largest), "\(largest)")
    }

    func testEveryCardStandsOnThePixelGridOfItsScreen() {
        for scale: CGFloat in [1, 2] {
            for width: CGFloat in [0, 113.7, 260.2, 408] {
                for height: CGFloat in [0, 41, 60.5, 500] {
                    let size = card(measuring: CGSize(width: width, height: height))
                    let frame = PillLayout(scale: scale).geometry(of: .answering(size)).voice
                    let pixels = frame.applying(CGAffineTransform(scaleX: scale, y: scale))
                    XCTAssertEqual(pixels, pixels.integral, "\(frame) at \(scale)x")
                }
            }
        }
    }

    func testWhileAnAnswerStreamsTheCardStaysAtItsWidestAndOnlyGrowsTaller() {
        let oneWord = PillLayout(scale: 2, measuringAnswer: { _, _ in CGSize(width: 40, height: 20) })
        XCTAssertEqual(oneWord.streamingCardSize(answer: "Could", showingFailure: false, growingFrom: nil),
                       CGSize(width: 440, height: 76))
        XCTAssertEqual(oneWord.streamingCardSize(answer: "Could", showingFailure: false, growingFrom: CGSize(width: 300, height: 136)),
                       CGSize(width: 440, height: 136))
        let threeLines = PillLayout(scale: 2, measuringAnswer: { _, _ in CGSize(width: 408, height: 60) })
        XCTAssertEqual(threeLines.streamingCardSize(answer: "…", showingFailure: false, growingFrom: CGSize(width: 440, height: 76)),
                       CGSize(width: 440, height: 116))
        XCTAssertEqual(threeLines.streamingCardSize(answer: "…", showingFailure: true, growingFrom: CGSize(width: 440, height: 76)),
                       CGSize(width: 440, height: 144))
        let endless = PillLayout(scale: 2, measuringAnswer: { _, _ in CGSize(width: 408, height: 900) })
        XCTAssertEqual(endless.streamingCardSize(answer: "…", showingFailure: false, growingFrom: nil).height, 360)
    }

    func testOnlyAOneLineAnswerSettlesNarrowerThanTheWidestCard() {
        XCTAssertEqual(card(measuring: CGSize(width: 300.3, height: 20)).width, 334)
        XCTAssertEqual(card(measuring: CGSize(width: 300.3, height: 40)).width, 440)
        XCTAssertEqual(card(measuring: CGSize(width: 120, height: 68)).width, 440)
    }

    func testOnceWholeTheAnswerSettlesIntoACardNoLargerThanTheOneItStreamedIn() {
        for text in [CGSize(width: 0, height: 0), CGSize(width: 37, height: 20), CGSize(width: 300.3, height: 48),
                     CGSize(width: 408, height: 120), CGSize(width: 408, height: 900)] {
            let layout = PillLayout(scale: 2, measuringAnswer: { _, _ in text })
            let streamed = layout.streamingCardSize(answer: "…", showingFailure: false, growingFrom: CGSize(width: 440, height: 200))
            let settled = layout.cardSize(answer: "…", showingFailure: false)
            XCTAssertLessThanOrEqual(settled.width, streamed.width, "\(text)")
            XCTAssertLessThanOrEqual(settled.height, streamed.height, "\(text)")
        }
    }

    func testTheAnswerRestsInWhatTheCardLeavesUnderItsHeader() {
        for (text, failure) in [(CGSize(width: 100, height: 20), false), (CGSize(width: 408, height: 60), true),
                                (CGSize(width: 408, height: 48), false)] {
            let card = PillLayout(scale: 2, measuringAnswer: { _, _ in text }).cardSize(answer: "…", showingFailure: failure)
            XCTAssertEqual(PillLayout.answerHeight(inCardOf: card.height, showingFailure: failure), text.height, "\(text)")
        }
        XCTAssertEqual(PillLayout.answerHeight(inCardOf: 360, showingFailure: false), 304)
    }

    private func card(measuring text: CGSize) -> CGSize {
        PillLayout(scale: 2, measuringAnswer: { _, _ in text }).cardSize(answer: "answer", showingFailure: false)
    }
}

final class PillCardPoseTests: XCTestCase {
    private let layout = PillLayout(scale: 2)
    private let answering = PillState.answering(CGSize(width: 300, height: 140))

    func testTheCardAbsorbsTheDropIntoOneGlassAndShowsItsWordsOnlyOnceShown() {
        let frame = layout.geometry(of: answering).voice
        for (stage, presence) in [(PillScene.Stage.forming, 0.0), (.shown, 1), (.leaving, 0)] {
            let pose = layout.pose(of: PillScene(state: answering, stage: stage))
            XCTAssertEqual(pose.drop, frame, "\(stage)")
            XCTAssertEqual(pose.voice, frame, "\(stage)")
            XCTAssertEqual(pose.card, PillCard(frame: frame, presence: presence), "\(stage)")
        }
        XCTAssertNil(layout.pose(of: PillScene(state: .processing)).card)
    }

    func testThePillsInksStayUnlitWhereTheLeavingPillLeftThem() {
        let leaving = layout.pose(of: PillScene(state: .processing, stage: .leaving))
        for stage in [PillScene.Stage.forming, .shown, .leaving] {
            let card = layout.pose(of: PillScene(state: answering, stage: stage))
            XCTAssertEqual(card.marks, leaving.marks, "\(stage)")
            XCTAssertEqual([card.recordingDot, card.commandSign, card.lock], [leaving.recordingDot, leaving.commandSign, leaving.lock])
            XCTAssertTrue(card.marks.allSatisfy { $0.opacity == 0 })
            XCTAssertNil(card.failure)
        }
    }

    func testTheDropDrawsNoGlassOfItsOwnWhileACardShows() {
        for stage in [PillScene.Stage.forming, .shown, .leaving] {
            XCTAssertFalse(layout.pose(of: PillScene(state: answering, stage: stage)).drawsDrop, "\(stage)")
        }
        for state in [PillState.holding, .handsFree, .processing, .failed("Sin conexión")] {
            for stage in [PillScene.Stage.budding, .forming, .shown, .leaving] {
                XCTAssertTrue(layout.pose(of: PillScene(state: state, stage: stage)).drawsDrop, "\(state) \(stage)")
            }
        }
    }

    func testTheCardsContentTopRidesTheGlassTopAtEveryMomentOfEveryCardTransition() {
        let choreography = PillChoreography(reducesMotion: false)
        let narrow = PillState.answering(CGSize(width: 440, height: 76))
        let tall = PillState.answering(CGSize(width: 440, height: 236))
        let settled = PillState.answering(CGSize(width: 302, height: 104))
        let journeys: [(PillScene?, [PillBeat])] = [
            (PillScene(state: .processing), choreography.show(narrow, over: PillScene(state: .processing))),
            (PillScene(state: narrow), choreography.show(tall, over: PillScene(state: narrow))),
            (PillScene(state: tall), choreography.show(settled, over: PillScene(state: tall))),
            (PillScene(state: tall), choreography.hide(PillScene(state: tall))),
            (PillScene(state: tall), choreography.show(.holding, over: PillScene(state: tall))),
        ]
        for (from, beats) in journeys {
            let scenes = ([from] + beats.map(\.scene)).compactMap { $0 }
            for (start, end) in zip(scenes, scenes.dropFirst()) {
                for step in 0...50 {
                    let progress = CGFloat(step) / 50
                    let (before, after) = (layout.pose(of: start), layout.pose(of: end))
                    guard let top = contentTop(from: before, to: after, at: progress) else { continue }
                    let glassTop = before.voice.minY + (after.voice.minY - before.voice.minY) * progress
                    XCTAssertEqual(top, glassTop, accuracy: 1e-9, "\(progress) of the way from \(start) to \(end)")
                }
            }
        }
    }

    /// The content lays out at the card's frame and moves with it; it arrives and leaves riding
    /// its `arrivalOffset`, the distance between the pill's top and the card's.
    private func contentTop(from start: PillPose, to end: PillPose, at progress: CGFloat) -> CGFloat? {
        switch (start.card, end.card) {
        case let (from?, to?): from.frame.minY + (to.frame.minY - from.frame.minY) * progress
        case let (nil, to?): to.frame.minY + to.arrivalOffset * (1 - progress)
        case let (from?, nil): from.frame.minY + from.arrivalOffset * progress
        case (nil, nil): nil
        }
    }

    func testTheCardIsAQuietStateThatNeverListens() {
        XCTAssertTrue(answering.isAnswer)
        XCTAssertFalse(answering.isListening)
        XCTAssertFalse(PillState.processing.isAnswer)
        XCTAssertEqual(answering.accessibilityLabel, "Respuesta de Susurro")
    }
}
