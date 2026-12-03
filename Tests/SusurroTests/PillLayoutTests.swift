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

    func testProcessingFoldsIntoOneCapsuleWithThreeFivePointDotsFivePointsApart() {
        let processing = geometry(of: .processing)
        XCTAssertNil(processing.drop)
        XCTAssertNil(processing.sign)
        XCTAssertEqual(processing.voice, CGRect(x: 134, y: 32, width: 52, height: 32))
        XCTAssertEqual(processing.dots.map(\.minX), [147, 157, 167])
        XCTAssertEqual(Set(processing.dots.map(\.size)), [CGSize(width: 5, height: 5)])
        XCTAssertEqual(Set(processing.dots.map(\.minY)), [45])
    }

    func testAnErrorFitsItsReasonRoundedUpToAnEvenWidthBesideTheWarning() {
        let failure = PillLayout.geometry(of: .failed("Sin conexión con Groq")) { _ in 138.86 }
        XCTAssertNil(failure.drop)
        XCTAssertEqual(failure.reason, CGRect(x: 102, y: 40, width: 140, height: 16))
        XCTAssertEqual(failure.sign, CGRect(x: 78, y: 40, width: 18, height: 16))
        XCTAssertEqual(failure.voice, CGRect(x: 65, y: 32, width: 190, height: 32))
    }

    func testAnErrorNeverGrowsPastThreeHundredPoints() {
        let failure = PillLayout.geometry(of: .failed("a very long reason")) { _ in 600 }
        XCTAssertEqual(failure.voice, CGRect(x: 10, y: 32, width: 300, height: 32))
        XCTAssertEqual(failure.reason?.width, 250)
        XCTAssertEqual(failure.reason?.maxX, failure.voice.maxX - 13)
    }

    func testEveryRestingShapeAndSlotStandsOnWholePoints() {
        for geometry in everyRestingGeometry {
            for frame in geometry.frames {
                XCTAssertEqual(frame, frame.integral, "\(frame) in \(geometry)")
            }
        }
    }

    func testEveryGroupIsEvenWideSoItCentersOnTheWholePointAtTheCenterOfThePanel() {
        for geometry in everyRestingGeometry {
            XCTAssertTrue(Int(geometry.group.width).isMultiple(of: 2), "\(geometry.group)")
            XCTAssertEqual(geometry.group.midX, PillLayout.panel.midX)
            XCTAssertEqual(geometry.group.midY, PillLayout.panel.midY)
        }
    }

    func testEveryMarkStaysInsideItsGlassWithinHalfAPointOfItsCenter() {
        for geometry in everyRestingGeometry {
            let marks = geometry.bars + geometry.dots + [geometry.sign, geometry.reason].compactMap { $0 }
            for mark in marks {
                let glass = geometry.drop.flatMap { $0.contains(mark) ? $0 : nil } ?? geometry.voice
                XCTAssertTrue(glass.contains(mark), "\(mark) outside \(glass)")
                XCTAssertLessThanOrEqual(abs(mark.midY - glass.midY), 0.5, "\(mark) in \(glass)")
            }
            let content = (geometry.bars + geometry.dots).reduce(CGRect.null) { $0.union($1) }
            if !content.isNull {
                XCTAssertLessThanOrEqual(abs(content.midX - geometry.voice.midX), 0.5, "\(content) in \(geometry.voice)")
            }
        }
    }

    func testBarsRiseFromSixToTwentyPointsWithTheVoiceAndFlattenIntoRoundDots() {
        XCTAssertEqual(PillLayout.barHeight(loudness: 0, sway: 1), 6)
        XCTAssertEqual(PillLayout.barHeight(loudness: 1, sway: 1), 20)
        XCTAssertEqual(PillLayout.barHeight(loudness: 0.5, sway: 0.6), 10.2, accuracy: 1e-9)
        XCTAssertEqual(PillLayout.flatBarHeight, geometry(of: .holding).bars.first?.width)
    }

    private var everyRestingGeometry: [PillGeometry] {
        [geometry(of: .holding), geometry(of: .handsFree), geometry(of: .processing)]
            + reasonWidths.map { width in PillLayout.geometry(of: .failed("reason")) { _ in width } }
    }

    private func geometry(of state: PillState) -> PillGeometry {
        PillLayout.geometry(of: state) { _ in 0 }
    }
}

private extension PillGeometry {
    var frames: [CGRect] {
        [drop, voice, sign, reason].compactMap { $0 } + bars + dots
    }
}
