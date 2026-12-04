import AppKit
import XCTest
@testable import Susurro

final class TextInjectorTests: XCTestCase {
    private let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private var pasteboard: NSPasteboard!

    override func setUp() {
        super.setUp()
        pasteboard = NSPasteboard(name: NSPasteboard.Name("com.local.susurro.tests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.setString("lo que ya había copiado", forType: .string)
    }

    override func tearDown() {
        pasteboard.releaseGlobally()
        super.tearDown()
    }

    func testABorrowedClipboardCarriesTheTextAsTransientAndThenGivesTheUsersCopyBack() {
        var seenByThePaste: (text: String?, transient: Bool)?
        TextInjector.Clipboard.borrowed.carry("Nos vemos el jueves.", on: pasteboard) {
            seenByThePaste = (pasteboard.string(forType: .string), pasteboard.types?.contains(transient) == true)
        }
        XCTAssertEqual(seenByThePaste?.text, "Nos vemos el jueves.")
        XCTAssertEqual(seenByThePaste?.transient, true)
        waitPastTheRestore()
        XCTAssertEqual(pasteboard.string(forType: .string), "lo que ya había copiado")
    }

    func testSavedDataRidesTheClipboardConcealedSoClipboardManagersSkipIt() {
        var seenByThePaste: (concealed: Bool, transient: Bool)?
        TextInjector.Clipboard.borrowed.carry("12345678Z", customData: NSPasteboard.concealedMarker,
                                              on: pasteboard) {
            let types = pasteboard.types ?? []
            seenByThePaste = (types.contains(.init("org.nspasteboard.ConcealedType")), types.contains(transient))
        }
        XCTAssertEqual(seenByThePaste?.concealed, true)
        XCTAssertEqual(seenByThePaste?.transient, true)
        waitPastTheRestore()
        XCTAssertEqual(pasteboard.string(forType: .string), "lo que ya había copiado")
    }

    func testAHandedOverClipboardKeepsTheTextAsARegularCopyAfterThePaste() {
        var pastes = 0
        TextInjector.Clipboard.handedOver.carry("Nos vemos el jueves.", on: pasteboard) { pastes += 1 }
        waitPastTheRestore()
        XCTAssertEqual(pastes, 1)
        XCTAssertEqual(pasteboard.string(forType: .string), "Nos vemos el jueves.")
        XCTAssertEqual(pasteboard.types?.contains(transient), false)
    }

    private func waitPastTheRestore() {
        let elapsed = expectation(description: "the restore window elapsed")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { elapsed.fulfill() }
        wait(for: [elapsed], timeout: 2)
    }
}
