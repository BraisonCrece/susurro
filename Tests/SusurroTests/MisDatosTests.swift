import XCTest
@testable import Susurro

final class MisDatosTests: XCTestCase {
    private let spanish = Locale(identifier: "es")

    private let home = Address(name: "Mi casa", street: "Rúa Real", number: "12", extra: "3.º B",
                               postalCode: "15003", city: "A Coruña", province: "A Coruña", country: "ES")
    private let mothers = Address(name: "Casa de mi madre", street: "Calle Mayor", number: "5",
                                  postalCode: "28013", city: "Madrid", province: "Madrid", country: "ES")

    private var vault: Vault {
        var profile = Profile()
        profile.givenName = "Brais"
        profile.firstSurname = "Díaz"
        profile.secondSurname = "Pérez"
        profile.birthDate = "1990-03-14"
        profile.nationality = "ES"
        profile.idDocument = "12345678Z"
        profile.emails = [LabeledValue(label: "Personal", value: "brais@personal.example"),
                          LabeledValue(label: "Trabajo", value: "brais@trabajo.example")]
        profile.phones = [LabeledValue(label: "Móvil", value: "+34 600 111 222")]
        profile.addresses = [home, mothers]
        profile.extras = [LabeledValue(label: "Matrícula", value: "1234 BCD")]
        return Vault(profile: profile, snippets: [Snippet(name: "Firma", text: "Un saludo,\nBrais")])
    }

    private var catalog: DataCatalog { DataCatalog(vault: vault, locale: spanish) }

    private func value(_ id: String, in field: FieldKind = .unknown) -> String? {
        catalog.item(withID: id)?.text(for: field)
    }

    // MARK: - Storage format

    func testVaultSurvivesAJSONRoundTrip() throws {
        let data = try JSONEncoder().encode(vault)
        XCTAssertEqual(try JSONDecoder().decode(Vault.self, from: data), vault)
    }

    func testMissingKeysDecodeToEmptyValuesSoOlderDataKeepsLoading() throws {
        XCTAssertEqual(try JSONDecoder().decode(Vault.self, from: Data("{}".utf8)), Vault())

        let partial = #"{"profile":{"givenName":"Brais","addresses":[{"name":"Mi casa"}]}}"#
        let decoded = try JSONDecoder().decode(Vault.self, from: Data(partial.utf8))
        XCTAssertEqual(decoded.profile.givenName, "Brais")
        XCTAssertEqual(decoded.profile.addresses, [Address(name: "Mi casa")])
        XCTAssertEqual(decoded.snippets, [])
    }

    // MARK: - Catalog

    func testCatalogNamesEveryFilledDatumAndMarksThePrincipalOfEachList() {
        XCTAssertEqual(catalog.items.map(\.id), [
            "card", "name.full", "name.given", "name.surnames", "birthDate", "nationality", "idDocument",
            "email.0", "email.1", "phone.0", "address.0", "address.1", "extra.0", "snippet.0",
        ])
        XCTAssertEqual(catalog.items.map(\.name), [
            "Ficha con todos mis datos", "Nombre completo", "Nombre de pila", "Apellidos", "Fecha de nacimiento",
            "Nacionalidad", "DNI/NIE", "Email · Personal (principal)", "Email · Trabajo", "Teléfono · Móvil",
            "Dirección · Mi casa (principal)", "Dirección · Casa de mi madre", "Matrícula",
            "Fragmento · Firma",
        ])
    }

    func testEmptyFieldsAndBlankRowsAreLeftOutOfTheCatalog() {
        var profile = Profile()
        profile.givenName = "Brais"
        profile.emails = [LabeledValue(label: "Personal", value: "  ")]
        let catalog = DataCatalog(vault: Vault(profile: profile, snippets: [Snippet(name: "Vacío", text: "")]),
                                  locale: spanish)

        XCTAssertEqual(catalog.items.map(\.id), ["name.full", "name.given"], "a card of one datum is just that datum")
        XCTAssertTrue(DataCatalog(vault: Vault(), locale: spanish).isEmpty)
    }

    func testTheCardGathersThePrincipalDataOneLinePerDatumWhereTheFieldAllowsIt() throws {
        XCTAssertEqual(value("card", in: .multiLine), """
            Brais Díaz Pérez
            DNI/NIE: 12345678Z
            Fecha de nacimiento: 14/03/1990
            Nacionalidad: España
            Email: brais@personal.example
            Teléfono: +34 600 111 222
            Dirección: Rúa Real 12, 3.º B, 15003 A Coruña, España
            """)
        let line = try XCTUnwrap(value("card", in: .singleLine))
        XCTAssertFalse(line.contains("\n"))
        XCTAssertTrue(line.hasPrefix("Brais Díaz Pérez · DNI/NIE: 12345678Z · "))
    }

    func testUnlabeledRowsAreNumberedOnlyWhenThereIsMoreThanOne() {
        var profile = Profile()
        profile.emails = [LabeledValue(label: "", value: "a@example.com"),
                          LabeledValue(label: "", value: "b@example.com")]
        profile.phones = [LabeledValue(label: "", value: "600")]
        let names = DataCatalog(vault: Vault(profile: profile), locale: spanish).items.map(\.name)

        XCTAssertEqual(names, ["Ficha con todos mis datos", "Email 1 (principal)", "Email 2", "Teléfono"])
    }

    func testPersonalValuesAreFormattedForTheUsersLanguage() {
        XCTAssertEqual(value("name.full"), "Brais Díaz Pérez")
        XCTAssertEqual(value("name.given"), "Brais")
        XCTAssertEqual(value("name.surnames"), "Díaz Pérez")
        XCTAssertEqual(value("birthDate"), "14/03/1990")
        XCTAssertEqual(value("nationality"), "España")
        XCTAssertEqual(value("idDocument"), "12345678Z")
        XCTAssertEqual(value("email.1"), "brais@trabajo.example")
        XCTAssertEqual(value("phone.0"), "+34 600 111 222")
        XCTAssertEqual(value("extra.0"), "1234 BCD")
    }

    func testSnippetsArePastedExactlyAsSavedInAnyField() {
        XCTAssertEqual(value("snippet.0", in: .singleLine), "Un saludo,\nBrais")
        XCTAssertEqual(value("snippet.0", in: .multiLine), "Un saludo,\nBrais")
    }

    func testAddressesTakeSeveralLinesOnlyInMultiLineFields() throws {
        let multi = try XCTUnwrap(value("address.0", in: .multiLine))
        XCTAssertTrue(multi.hasPrefix("Rúa Real 12, 3.º B\n"))
        XCTAssertTrue(multi.contains("15003 A Coruña"))
        XCTAssertFalse(multi.contains("A Coruña A Coruña"), "the province repeats the city")

        for field in [FieldKind.singleLine, .unknown] {
            let line = try XCTUnwrap(value("address.0", in: field))
            XCTAssertFalse(line.contains("\n"))
            XCTAssertTrue(line.hasPrefix("Rúa Real 12, 3.º B, 15003 A Coruña"))
        }
    }

    // MARK: - Asking the model which item to insert

    func testThePromptListsItemNamesButNeverTheirValues() {
        let prompt = InsertPrompt.user(instruction: "pon mi email del trabajo", catalog: catalog)

        XCTAssertTrue(prompt.contains("pon mi email del trabajo"))
        for item in catalog.items {
            XCTAssertTrue(prompt.contains("\(item.id): \(item.name)"), item.id)
        }
        let values = ["Brais", "Díaz", "1990", "12345678Z", "brais@personal.example", "brais@trabajo.example",
                      "600 111 222", "Rúa Real", "15003", "Calle Mayor", "28013", "1234 BCD", "Un saludo"]
        for value in values {
            XCTAssertFalse(prompt.contains(value), "a saved value leaked into the prompt: \(value)")
            XCTAssertFalse(InsertPrompt.system.contains(value))
        }
    }

    func testThePromptSaysSoWhenNothingIsSaved() {
        let prompt = InsertPrompt.user(instruction: "pon mi firma", catalog: DataCatalog(vault: Vault(), locale: spanish))
        XCTAssertTrue(prompt.contains("pon mi firma"))
        XCTAssertTrue(prompt.contains("(none saved)"))
    }

    func testTheReplyPicksAnExistingItem() {
        XCTAssertEqual(InsertPrompt.decision(from: #"{"insert":"email.1"}"#, catalog: catalog),
                       .insert(id: "email.1"))
        XCTAssertEqual(InsertPrompt.decision(from: "```json\n{\"insert\": \"address.1\"}\n```", catalog: catalog),
                       .insert(id: "address.1"))
    }

    func testTheReplyCanAskForASelectionOrFindNothing() {
        XCTAssertEqual(InsertPrompt.decision(from: #"{"needsSelection":true}"#, catalog: catalog), .needsSelection)
        XCTAssertEqual(InsertPrompt.decision(from: #"{"none":true}"#, catalog: catalog), .none)
    }

    func testTheReplyNamesWhatWasAskedForButIsNotSaved() {
        XCTAssertEqual(InsertPrompt.decision(from: #"{"missing":"IBAN"}"#, catalog: catalog), .missing("IBAN"))
        XCTAssertEqual(InsertPrompt.decision(from: #"{"missing":"  "}"#, catalog: catalog), .none)
        XCTAssertEqual(InsertPrompt.decision(from: #"{"missing":"número de la tarjeta sanitaria europea"}"#,
                                             catalog: catalog),
                       .missing("número de la tarjeta s…"), "the pill has room for a short name only")
    }

    func testUnknownIDsAndUnreadableRepliesInsertNothing() {
        XCTAssertEqual(InsertPrompt.decision(from: #"{"insert":"iban.0"}"#, catalog: catalog), .none)
        XCTAssertEqual(InsertPrompt.decision(from: "brais@trabajo.example", catalog: catalog), .none)
        XCTAssertEqual(InsertPrompt.decision(from: "", catalog: catalog), .none)
    }
}
