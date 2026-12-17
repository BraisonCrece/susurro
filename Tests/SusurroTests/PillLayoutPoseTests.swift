import SwiftUI
import XCTest
@testable import Susurro

final class PillPoseTests: XCTestCase {
    private let layout = PillLayout(scale: 2) { _ in 138.86 }
    private let failure = PillState.failed("Sin conexión con Groq")

    func testABuddingPillIsItsDropCenteredInItsBandWithTheVoiceASeedAtItsTrailingEdgeAndNothingLit() {
        let budding = pose(.holding, .budding)
        XCTAssertEqual(budding.drop, CGRect(x: 244, y: 368, width: 32, height: 32))
        XCTAssertEqual(budding.voice, CGRect(x: 268, y: 380, width: 8, height: 8))
        XCTAssertEqual(budding.litInks, [])
    }

    func testWhileTheGlassFormsOnlyTheRecordingDotLightsUp() {
        let forming = pose(.holding, .forming)
        let rest = layout.geometry(of: .holding)
        XCTAssertEqual(forming.drop, rest.drop)
        XCTAssertEqual(forming.voice, rest.voice)
        XCTAssertEqual(forming.litInks, ["recording dot"])
    }

    func testAShownPillWearsTheRestingGeometryOfItsState() {
        let holding = pose(.holding)
        let rest = layout.geometry(of: .holding)
        XCTAssertEqual(holding.drop, rest.drop)
        XCTAssertEqual(holding.voice, rest.voice)
        XCTAssertEqual(holding.recordingDot, PillInk(frame: rest.sign ?? .null, opacity: 1))
        XCTAssertEqual(holding.marks.map(\.frame), rest.bars)
        XCTAssertEqual(holding.marks.map(\.hearing), [1, 1, 1, 1, 1])
        XCTAssertEqual(holding.marks.map(\.wave), [0, 0, 0, 0, 0])
        XCTAssertEqual(holding.litInks, ["recording dot", "mark 0", "mark 1", "mark 2", "mark 3", "mark 4"])
    }

    func testHandsFreeTradesTheRecordingDotForTheLockInTheSameDrop() {
        let holding = pose(.holding)
        let handsFree = pose(.handsFree)
        XCTAssertEqual(handsFree.drop, holding.drop)
        XCTAssertEqual(handsFree.lock, PillInk(frame: layout.geometry(of: .handsFree).sign ?? .null, opacity: 1))
        assertInk(handsFree.recordingDot, equals: PillInk(frame: holding.recordingDot.frame.scaledAboutItsCenter(by: 0.5), opacity: 0))
        assertInk(holding.lock, equals: PillInk(frame: handsFree.lock.frame.scaledAboutItsCenter(by: 0.5), opacity: 0))
        XCTAssertEqual(handsFree.litInks, ["lock", "mark 0", "mark 1", "mark 2", "mark 3", "mark 4"])
    }

    func testProcessingMeltsTheDropIntoTheWholeVoice() {
        let processing = pose(.processing)
        XCTAssertEqual(processing.voice, CGRect(x: 234, y: 368, width: 52, height: 32))
        XCTAssertEqual(processing.drop, processing.voice)
        XCTAssertEqual(pose(failure).drop, pose(failure).voice)
    }

    func testTheRecordingDotAndTheLockRideTheDropWhereverItGoes() {
        for scene in everyScene {
            let moment = layout.pose(of: scene)
            let roundEnd = moment.drop.height
            for (ink, natural) in [(moment.recordingDot, CGFloat(8)), (moment.lock, PillLayout.lockSize.width)] {
                XCTAssertEqual(ink.frame.midX, moment.drop.minX + roundEnd / 2, accuracy: 1e-9, "\(scene)")
                XCTAssertEqual(ink.frame.midY, moment.drop.midY, accuracy: 1e-9, "\(scene)")
                let shrink: CGFloat = ink.opacity > 0 ? 1 : 0.5
                XCTAssertEqual(ink.frame.width, natural * roundEnd / 32 * shrink, accuracy: 1e-9, "\(scene)")
            }
        }
    }

    func testTheMiddleBarsBecomeTheProcessingDotsAndTheOuterBarsFadeIntoTheirNeighbors() {
        let processing = pose(.processing)
        let dots = layout.geometry(of: .processing).dots
        XCTAssertEqual(processing.marks.map(\.frame), [dots[0], dots[0], dots[1], dots[2], dots[2]])
        XCTAssertEqual(processing.marks.map(\.opacity), [0, 1, 1, 1, 0])
        XCTAssertEqual(processing.marks.map(\.hearing), [0, 0, 0, 0, 0])
        XCTAssertEqual(processing.marks.map(\.wave), Array(repeating: PillLayout.waveHeight, count: 5))
        XCTAssertEqual((0..<5).map(PillLayout.dot(ofMark:)), [0, 0, 1, 2, 2])
    }

    func testCancellingFlattensEveryBarIntoARoundDotThatStopsHearing() {
        let flat = layout.pose(of: PillScene(state: .holding, isFlattened: true))
        for (mark, bar) in zip(flat.marks, layout.geometry(of: .holding).bars) {
            XCTAssertEqual(mark.frame.size, CGSize(width: 3, height: 3))
            XCTAssertEqual(mark.frame.midX, bar.midX)
            XCTAssertEqual(mark.frame.midY, bar.midY)
            XCTAssertEqual(mark.hearing, 0)
            XCTAssertEqual(mark.opacity, 1)
        }
    }

    func testAnErrorLightsItsWarningAndReasonAndNothingElse() {
        let failed = pose(failure)
        let rest = layout.geometry(of: failure)
        XCTAssertEqual(failed.failure?.reason, "Sin conexión con Groq")
        XCTAssertEqual(failed.failure?.warning, PillInk(frame: rest.sign ?? .null, opacity: 1))
        XCTAssertEqual(failed.failure?.text, PillInk(frame: rest.reason ?? .null, opacity: 1))
        XCTAssertEqual(failed.failure?.textSize, rest.reason?.size)
        XCTAssertEqual(failed.litInks, ["warning", "reason"])
        XCTAssertNil(pose(.processing).failure)
    }

    func testAConfirmationLightsItsCheckAndMessageAndNothingElse() {
        let confirmedState = PillState.confirmed("#148 creada en whitebox")
        let shown = pose(confirmedState)
        let rest = layout.geometry(of: confirmedState)
        XCTAssertEqual(shown.confirmation?.message, "#148 creada en whitebox")
        XCTAssertEqual(shown.confirmation?.check, PillInk(frame: rest.sign ?? .null, opacity: 1))
        XCTAssertEqual(shown.confirmation?.text, PillInk(frame: rest.reason ?? .null, opacity: 1))
        XCTAssertEqual(shown.confirmation?.textSize, rest.reason?.size)
        XCTAssertNil(shown.failure)
        XCTAssertNil(pose(.processing).confirmation)
    }

    func testLeavingDimsEveryInkAndShrinksItTowardsTheCenterOfItsGlassWhileTheGlassStays() {
        let shown = pose(.holding)
        let leaving = pose(.holding, .leaving)
        XCTAssertEqual(leaving.drop, shown.drop)
        XCTAssertEqual(leaving.voice, shown.voice)
        XCTAssertEqual(leaving.litInks, [])
        let dot = leaving.recordingDot.frame
        for (measured, expected) in zip([dot.minX, dot.minY, dot.width, dot.height], [228, 382, 4, 4] as [CGFloat]) {
            XCTAssertEqual(measured, expected, accuracy: 1e-9)
        }
        let voice = shown.voice
        for (gone, mark) in zip(leaving.marks, shown.marks) {
            XCTAssertEqual(gone.frame.midX - voice.midX, (mark.frame.midX - voice.midX) * 0.85, accuracy: 1e-9)
            XCTAssertEqual(gone.frame.height, mark.frame.height * 0.85, accuracy: 1e-9)
        }
        XCTAssertEqual(pose(failure, .leaving).litInks, [])
    }

    func testEveryLitInkStaysInsideTheGlassAtEveryMomentOfEveryMorph() {
        for (start, end) in morphs {
            for progress in steps {
                let moment = layout.pose(of: start).blended(towards: layout.pose(of: end), by: progress)
                for (name, ink) in moment.namedInks where ink.opacity > 0 {
                    XCTAssertTrue(moment.glassHolds(ink.frame), "\(name) at \(ink.frame) leaves the glass \(progress) of the way from \(start) to \(end)")
                }
            }
        }
    }

    func testTheGlassStaysCenteredInThePanelAtEveryMomentOfEveryMorph() {
        for (start, end) in morphs {
            for progress in steps {
                let moment = layout.pose(of: start).blended(towards: layout.pose(of: end), by: progress)
                XCTAssertEqual(moment.drop.union(moment.voice).midX, PillLayout.panel.midX, accuracy: 1e-9,
                               "\(progress) of the way from \(start) to \(end)")
            }
        }
    }

    func testTheGlassShapeTracesEveryPillAsACapsuleAtEveryMomentOfEveryMorph() {
        for (start, end) in morphs {
            for progress in steps {
                let moment = layout.pose(of: start).blended(towards: layout.pose(of: end), by: progress)
                for glass in [moment.drop, moment.voice] {
                    XCTAssertEqual(PillGlass.shape.path(in: glass).description, Capsule().path(in: glass).description,
                                   "\(glass) \(progress) of the way from \(start) to \(end)")
                }
            }
        }
    }

    private var morphs: [(PillScene, PillScene)] {
        let choreography = PillChoreography(reducesMotion: false)
        let states: [PillState] = [.holding, .handsFree, .processing, failure]
        let shows = ([nil] + everyScene).flatMap { from in states.map { (from, choreography.show($0, over: from)) } }
        let exits: [(PillScene?, [PillBeat])] = everyScene.flatMap { from in [(from, choreography.hide(from)), (from, choreography.cancel(from))] }
        return (shows + exits).flatMap { from, beats in
            let scenes = ([from] + beats.map(\.scene)).compactMap { $0 }
            return Array(zip(scenes, scenes.dropFirst()))
        }
    }

    private var steps: [CGFloat] {
        (0...50).map { CGFloat($0) / 50 }
    }

    private var everyScene: [PillScene] {
        let states: [PillState] = [.holding, .handsFree, .processing, failure]
        let stages: [PillScene.Stage] = [.budding, .forming, .shown, .leaving]
        return states.flatMap { state in stages.map { scene(state, $0) } }
    }

    private func assertInk(_ ink: PillInk, equals expected: PillInk, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(ink.opacity, expected.opacity, file: file, line: line)
        let measured = [ink.frame.minX, ink.frame.minY, ink.frame.width, ink.frame.height]
        let wanted = [expected.frame.minX, expected.frame.minY, expected.frame.width, expected.frame.height]
        for (value, target) in zip(measured, wanted) {
            XCTAssertEqual(value, target, accuracy: 1e-9, file: file, line: line)
        }
    }

    private func scene(_ state: PillState, _ stage: PillScene.Stage = .shown) -> PillScene {
        PillScene(state: state, stage: stage)
    }

    private func pose(_ state: PillState, _ stage: PillScene.Stage = .shown) -> PillPose {
        layout.pose(of: scene(state, stage))
    }
}

private extension PillPose {
    var namedInks: [(String, PillInk)] {
        [("recording dot", recordingDot), ("lock", lock)]
            + marks.enumerated().map { ("mark \($0.offset)", PillInk(frame: $0.element.frame, opacity: $0.element.opacity)) }
            + (failure.map { [("warning", $0.warning), ("reason", $0.text)] } ?? [])
    }

    var litInks: [String] {
        namedInks.filter { $0.1.opacity > 0 }.map(\.0)
    }

    func blended(towards end: PillPose, by progress: CGFloat) -> PillPose {
        var moment = end
        moment.drop = drop.blended(towards: end.drop, by: progress)
        moment.voice = voice.blended(towards: end.voice, by: progress)
        moment.recordingDot = recordingDot.blended(towards: end.recordingDot, by: progress)
        moment.lock = lock.blended(towards: end.lock, by: progress)
        moment.marks = zip(marks, end.marks).map { start, finish in
            var mark = finish
            mark.frame = start.frame.blended(towards: finish.frame, by: progress)
            mark.opacity = start.opacity + (finish.opacity - start.opacity) * progress
            return mark
        }
        moment.failure = failure.blended(towards: end.failure, by: progress)
        return moment
    }

    func glassHolds(_ ink: CGRect) -> Bool {
        let corners = [CGPoint(x: ink.minX, y: ink.minY), CGPoint(x: ink.maxX, y: ink.minY),
                       CGPoint(x: ink.minX, y: ink.maxY), CGPoint(x: ink.maxX, y: ink.maxY)]
        return corners.allSatisfy { corner in drop.roundHolds(corner) || voice.roundHolds(corner) }
    }
}

private extension PillInk {
    func blended(towards end: PillInk, by progress: CGFloat) -> PillInk {
        PillInk(frame: frame.blended(towards: end.frame, by: progress), opacity: opacity + (end.opacity - opacity) * progress)
    }

    func faded(by share: CGFloat) -> PillInk {
        PillInk(frame: frame, opacity: opacity * share)
    }
}

private extension Optional where Wrapped == PillFailure {
    func blended(towards end: PillFailure?, by progress: CGFloat) -> PillFailure? {
        switch (self, end) {
        case let (start?, end?): start.blended(towards: end, by: progress)
        case let (start?, nil): start.faded(by: 1 - progress)
        case let (nil, end?): end.faded(by: progress)
        case (nil, nil): nil
        }
    }
}

private extension PillFailure {
    func blended(towards end: PillFailure, by progress: CGFloat) -> PillFailure {
        PillFailure(reason: end.reason, warning: warning.blended(towards: end.warning, by: progress),
                    text: text.blended(towards: end.text, by: progress), textSize: end.textSize)
    }

    func faded(by share: CGFloat) -> PillFailure {
        PillFailure(reason: reason, warning: warning.faded(by: share), text: text.faded(by: share), textSize: textSize)
    }
}

private extension CGRect {
    func blended(towards end: CGRect, by progress: CGFloat) -> CGRect {
        CGRect(x: minX + (end.minX - minX) * progress, y: minY + (end.minY - minY) * progress,
               width: width + (end.width - width) * progress, height: height + (end.height - height) * progress)
    }

    func scaledAboutItsCenter(by factor: CGFloat) -> CGRect {
        insetBy(dx: width * (1 - factor) / 2, dy: height * (1 - factor) / 2)
    }

    func roundHolds(_ point: CGPoint) -> Bool {
        let radius = min(width, height) / 2
        let spine = insetBy(dx: radius, dy: radius)
        let nearest = CGPoint(x: min(max(point.x, spine.minX), spine.maxX), y: min(max(point.y, spine.minY), spine.maxY))
        return hypot(point.x - nearest.x, point.y - nearest.y) <= radius + 1e-9
    }
}
