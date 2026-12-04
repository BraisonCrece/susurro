import Foundation

/// The `Vault` as the settings form edits it: list rows carry a stable identity for SwiftUI,
/// and the birth date is a `Date` for the picker. Saving trims every value and drops the
/// rows left empty.
struct VaultDraft {
    struct Row: Identifiable {
        let id = UUID()
        var label = ""
        var value = ""
    }

    struct AddressRow: Identifiable {
        let id = UUID()
        var address: Address
    }

    struct SnippetRow: Identifiable {
        let id = UUID()
        var snippet: Snippet
    }

    var givenName = ""
    var firstSurname = ""
    var secondSurname = ""
    var birthDate: Date?
    var nationality = ""
    var idDocument = ""
    var emails: [Row] = []
    var phones: [Row] = []
    var addresses: [AddressRow] = []
    var extras: [Row] = []
    var snippets: [SnippetRow] = []

    init(_ vault: Vault, calendar: Calendar = .current) {
        let profile = vault.profile
        givenName = profile.givenName
        firstSurname = profile.firstSurname
        secondSurname = profile.secondSurname
        birthDate = profile.birthDate.flatMap { Self.date(fromISO: $0, in: calendar) }
        nationality = profile.nationality
        idDocument = profile.idDocument
        emails = profile.emails.map { Row(label: $0.label, value: $0.value) }
        phones = profile.phones.map { Row(label: $0.label, value: $0.value) }
        addresses = profile.addresses.map { AddressRow(address: $0) }
        extras = profile.extras.map { Row(label: $0.label, value: $0.value) }
        snippets = vault.snippets.map { SnippetRow(snippet: $0) }
    }

    var vault: Vault { vault(calendar: .current) }

    func vault(calendar: Calendar) -> Vault {
        let profile = Profile(
            givenName: givenName.trimmed,
            firstSurname: firstSurname.trimmed,
            secondSurname: secondSurname.trimmed,
            birthDate: birthDate.map { Self.iso(from: $0, in: calendar) },
            nationality: nationality.trimmed,
            idDocument: idDocument.trimmed,
            emails: Self.saved(emails),
            phones: Self.saved(phones),
            addresses: addresses.map(\.address.trimmed).filter { $0 != Address(name: "") },
            extras: Self.saved(extras))
        let snippets = snippets
            .map { Snippet(name: $0.snippet.name.trimmed, text: $0.snippet.text.trimmed) }
            .filter { !$0.name.isEmpty || !$0.text.isEmpty }
        return Vault(profile: profile, snippets: snippets)
    }

    private static func saved(_ rows: [Row]) -> [LabeledValue] {
        rows.map { LabeledValue(label: $0.label.trimmed, value: $0.value.trimmed) }.filter { !$0.value.isEmpty }
    }

    private static func date(fromISO iso: String, in calendar: Calendar) -> Date? {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static func iso(from date: Date, in calendar: Calendar) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }
}

private extension Address {
    var trimmed: Address {
        Address(name: name.trimmed, street: street.trimmed, number: number.trimmed, extra: extra.trimmed,
                postalCode: postalCode.trimmed, city: city.trimmed, province: province.trimmed,
                country: country.trimmed)
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
