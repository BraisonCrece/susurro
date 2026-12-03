import XCTest
@testable import Susurro

final class PillLayoutTests: XCTestCase {
    private let reasonWidths: [CGFloat] = [0, 30.86, 94.82, 138.86, 139, 249.5, 600]

    func testListeningIsADropThenAThreePointGapThenTheVoiceCapsuleCenteredInThePanel() {
        let holding = geometry(of: .holding)
        XCTAssertEqual(holding.drop, CGRect(x: 114, y: 32, width: 32, height: 32))
        XCTAssertEqual(holding.voice, CGRect(x: 149, y: 32, width: 57, height: 32))
        XCTAssertEqual(holding.voice.minX - (holding.drop?.maxX ?? 0), 3)
    }

    func testHandsFreeKeepsTheListeningGlassAndSwapsTheDotForALock() {
        let holding = geometry(of: .holding)
        let handsFree = geometry(of: .handsFree)
        XCTAssertEqual(handsFree.drop, holding.drop)
        XCTAssertEqual(handsFree.voice, holding.voice)
        XCTAssertEqual(handsFree.bars, holding.bars)
        XCTAssertEqual(holding.sign, CGRect(x: 126, y: 44, width: 8, height: 8))
        XCTAssertEqual(handsFree.sign, CGRect(x: 124, y: 41, width: 12, height: 14))
    }

    func testFiveBarsThreePointsWideAndFourApartFillThirtyOnePointsInTheMiddleOfTheVoice() {
        let bars = geometry(of: .holding).bars
        XCTAssertEqual(bars.map(\.minX), [162, 169, 176, 183, 190])
        XCTAssertEqual(Set(bars.map(\.size)), [CGSize(width: 3, height: 20)])
        XCTAssertEqual(Set(bars.map(\.minY)), [38])
        XCTAssertEqual((bars.last?.maxX ?? 0) - (bars.first?.minX ?? 0), 31)
    }

    func testProcessingFoldsIntoOneCapsuleWithThreeFivePointDotsOnTheHalfPointsOfARetinaScreen() {
        let processing = geometry(of: .processing)
        XCTAssertNil(processing.drop)
        XCTAssertNil(processing.sign)
        XCTAssertEqual(processing.voice, CGRect(x: 134, y: 32, width: 52, height: 32))
        XCTAssertEqual(processing.dots.map(\.minX), [147.5, 157.5, 167.5])
        XCTAssertEqual(Set(processing.dots.map(\.size)), [CGSize(width: 5, height: 5)])
        XCTAssertEqual(Set(processing.dots.map(\.minY)), [45.5])
    }

    func testOnAScreenWithoutRetinaTheDotsSnapToWholePoints() {
        let dots = PillLayout(scale: 1).geometry(of: .processing).dots
        XCTAssertEqual(dots.map(\.minX), [147, 157, 167])
        XCTAssertEqual(Set(dots.map(\.minY)), [45])
    }

    func testAnErrorFitsItsReasonRoundedUpToAnEvenWidthBesideTheWarning() {
        let failure = PillLayout(scale: 2) { _ in 138.86 }.geometry(of: .failed("Sin conexión con Groq"))
        XCTAssertNil(failure.drop)
        XCTAssertEqual(failure.reason, CGRect(x: 102, y: 40, width: 140, height: 16))
        XCTAssertEqual(failure.sign, CGRect(x: 78, y: 40, width: 18, height: 16))
        XCTAssertEqual(failure.voice, CGRect(x: 65, y: 32, width: 190, height: 32))
    }

    func testAnErrorNeverGrowsPastThreeHundredPoints() {
        let failure = PillLayout(scale: 2) { _ in 600 }.geometry(of: .failed("a very long reason"))
        XCTAssertEqual(failure.voice, CGRect(x: 10, y: 32, width: 300, height: 32))
        XCTAssertEqual(failure.reason?.width, 250)
        XCTAssertEqual(failure.reason?.maxX, failure.voice.maxX - 13)
    }

    func testEveryRestingShapeAndSlotStandsOnThePixelGridOfItsScreen() {
        for scale: CGFloat in [1, 2] {
            for geometry in everyRestingGeometry(scale: scale) {
                for frame in geometry.frames {
                    let pixels = frame.applying(CGAffineTransform(scaleX: scale, y: scale))
                    XCTAssertEqual(pixels, pixels.integral, "\(frame) at \(scale)x")
                }
            }
        }
    }

    func testEveryRestingPillIsEvenWideSoItCentersOnTheWholePointAtTheCenterOfThePanel() {
        for (layout, state) in everyRestingState(scale: 2) {
            let pose = layout.pose(of: PillScene(state: state))
            let glass = pose.drop.union(pose.voice)
            XCTAssertTrue(Int(glass.width).isMultiple(of: 2), "\(glass)")
            XCTAssertEqual(glass.midX, PillLayout.panel.midX)
            XCTAssertEqual(glass.midY, PillLayout.panel.midY)
        }
    }

    func testAnErrorWithoutWordsIsItsWarningAloneCenteredInItsCapsule() {
        let failure = PillLayout(scale: 2) { _ in 0 }.geometry(of: .failed(""))
        XCTAssertEqual(failure.voice, CGRect(x: 138, y: 32, width: 44, height: 32))
        XCTAssertEqual(failure.sign?.midX, failure.voice.midX)
        XCTAssertEqual(failure.reason?.width, 0)
        XCTAssertEqual(failure.reason?.height, 16)
    }

    func testThePillRestsFourteenPointsAboveTheBottomOfTheScreensVisibleFrameCenteredOnIt() {
        let visible = CGRect(x: 1512, y: 70, width: 1920, height: 1010)
        let origin = PillLayout.panelOrigin(onScreenWithVisibleFrame: visible)
        let glass = PillLayout(scale: 2).geometry(of: .processing).voice
        XCTAssertEqual(origin.x + PillLayout.panel.width / 2, visible.midX)
        XCTAssertEqual(origin.y + PillLayout.panel.height - glass.maxY, visible.minY + 14)
    }

    func testThePanelStandsOnWholePointsOnAnOddWideScreen() {
        let origin = PillLayout.panelOrigin(onScreenWithVisibleFrame: CGRect(x: 0, y: 25, width: 1511, height: 900))
        XCTAssertEqual(origin, CGPoint(x: (origin.x).rounded(), y: (origin.y).rounded()))
    }

    func testOnARetinaScreenEveryMarkSitsExactlyAtTheCenterOfItsGlass() {
        for geometry in everyRestingGeometry(scale: 2) {
            let marks = geometry.bars + geometry.dots + [geometry.sign, geometry.reason].compactMap { $0 }
            for mark in marks {
                let glass = geometry.drop.flatMap { $0.contains(mark) ? $0 : nil } ?? geometry.voice
                XCTAssertTrue(glass.contains(mark), "\(mark) outside \(glass)")
                XCTAssertEqual(mark.midY, glass.midY, "\(mark) in \(glass)")
            }
            let row = (geometry.bars + geometry.dots + [geometry.sign, geometry.reason].compactMap { geometry.drop == nil ? $0 : nil })
                .reduce(CGRect.null) { $0.union($1) }
            XCTAssertEqual(row.midX, geometry.voice.midX, "\(row) in \(geometry.voice)")
        }
    }

    func testBarsRiseFromSixToTwentyPointsWithTheVoiceAndFlattenIntoRoundDots() {
        XCTAssertEqual(PillLayout.barHeight(loudness: 0, sway: 1), 6)
        XCTAssertEqual(PillLayout.barHeight(loudness: 1, sway: 1), 20)
        XCTAssertEqual(PillLayout.barHeight(loudness: 0.5, sway: 0.6), 10.2, accuracy: 1e-9)
        XCTAssertEqual(PillLayout.flatBarHeight, geometry(of: .holding).bars.first?.width)
    }

    private func everyRestingGeometry(scale: CGFloat) -> [PillGeometry] {
        everyRestingState(scale: scale).map { layout, state in layout.geometry(of: state) }
    }

    private func everyRestingState(scale: CGFloat) -> [(PillLayout, PillState)] {
        let layout = PillLayout(scale: scale)
        return [(layout, .holding), (layout, .handsFree), (layout, .processing)]
            + reasonWidths.map { width in (PillLayout(scale: scale) { _ in width }, .failed("reason")) }
    }

    private func geometry(of state: PillState) -> PillGeometry {
        PillLayout(scale: 2).geometry(of: state)
    }
}

private extension PillGeometry {
    var frames: [CGRect] {
        [drop, voice, sign, reason].compactMap { $0 } + bars + dots
    }
}
