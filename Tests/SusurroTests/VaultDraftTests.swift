import XCTest
@testable import Susurro

final class VaultDraftTests: XCTestCase {
    private let vault = Vault(
        profile: Profile(givenName: "Brais", firstSurname: "Díaz", secondSurname: "Pérez",
                         birthDate: "1990-03-14", nationality: "ES", idDocument: "12345678Z",
                         emails: [LabeledValue(label: "Trabajo", value: "brais@trabajo.example")],
                         phones: [LabeledValue(label: "Móvil", value: "+34 600 111 222")],
                         addresses: [Address(name: "Casa de mi madre", street: "Calle Mayor", number: "5",
                                             postalCode: "28013", city: "Madrid", country: "ES")],
                         extras: [LabeledValue(label: "Matrícula", value: "1234 BCD")]),
        snippets: [Snippet(name: "Firma", text: "Un saludo,\nBrais")])

    func testEditingNothingGivesBackTheSameVault() {
        XCTAssertEqual(VaultDraft(vault).vault, vault)
    }

    func testTheBirthDateKeepsItsCalendarDayInAnyTimeZone() {
        for zone in ["Pacific/Kiritimati", "America/Los_Angeles", "UTC"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone)!
            XCTAssertEqual(VaultDraft(vault, calendar: calendar).vault(calendar: calendar).profile.birthDate,
                           "1990-03-14", zone)
        }
    }

    func testSavingTrimsValuesAndDropsRowsLeftEmpty() {
        var draft = VaultDraft(Vault())
        draft.givenName = "  Brais "
        draft.emails = [.init(label: " Personal ", value: " brais@personal.example "),
                        .init(label: "Trabajo", value: "   ")]
        draft.addresses = [.init(address: Address(name: "")), .init(address: Address(name: "Mi casa"))]
        draft.snippets = [.init(snippet: Snippet(name: "", text: " \n")),
                          .init(snippet: Snippet(name: "Firma", text: "Un saludo,\nBrais\n\n"))]

        let saved = draft.vault
        XCTAssertEqual(saved.profile.givenName, "Brais")
        XCTAssertEqual(saved.profile.emails, [LabeledValue(label: "Personal", value: "brais@personal.example")])
        XCTAssertEqual(saved.profile.addresses, [Address(name: "Mi casa")])
        XCTAssertEqual(saved.snippets, [Snippet(name: "Firma", text: "Un saludo,\nBrais")])
    }

    func testAClearedBirthDateIsSavedAsNone() {
        var draft = VaultDraft(vault)
        draft.birthDate = nil
        XCTAssertNil(draft.vault.profile.birthDate)
    }
}
