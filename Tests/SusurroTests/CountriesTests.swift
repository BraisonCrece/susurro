import XCTest
@testable import Susurro

final class CountriesTests: XCTestCase {
    func testTypedNamesResolveToTheirCodeIgnoringCaseAndAccents() {
        XCTAssertEqual(Countries.code(forTyped: "España"), "ES")
        XCTAssertEqual(Countries.code(forTyped: " espana "), "ES")
        XCTAssertEqual(Countries.code(forTyped: "alemania"), "DE")
    }

    func testAnythingElseIsKeptAsTyped() {
        XCTAssertEqual(Countries.code(forTyped: ""), "")
        XCTAssertEqual(Countries.code(forTyped: "Española"), "Española")
    }

    func testCodesShowTheirSpanishNameAndUnknownTextShowsAsIs() {
        XCTAssertEqual(Countries.name(for: "DE"), "Alemania")
        XCTAssertEqual(Countries.name(for: "Española"), "Española")
        XCTAssertEqual(Countries.name(for: ""), "")
    }

    func testSuggestionsStartWithTheNamesThatBeginWithWhatWasTyped() {
        let suggestions = Countries.suggestions(for: "esp", limit: 5)
        XCTAssertEqual(suggestions.first, "España")
        XCTAssertLessThanOrEqual(suggestions.count, 5)
        XCTAssertEqual(Countries.suggestions(for: "  ", limit: 5), [])
        XCTAssertEqual(Countries.suggestions(for: "España", limit: 5), [], "nothing left to suggest")
    }
}
