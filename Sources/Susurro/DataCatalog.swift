import Contacts
import Foundation

/// What the user can insert by voice, built from their `Vault`: each item has an id and a
/// name for the model to choose from, and a value that never leaves the Mac.
struct DataCatalog {
    struct Item: Equatable {
        enum Content: Equatable {
            case text(String)
            /// Several lines where the field takes them, joined by `inline` elsewhere: a line
            /// break pasted into a single-line web input glues the lines together.
            case lines([String], inline: String)
        }

        let id: String
        let name: String
        let content: Content

        func text(for field: FieldKind) -> String {
            switch content {
            case .text(let text): text
            case .lines(let lines, let inline): lines.joined(separator: field == .multiLine ? "\n" : inline)
            }
        }
    }

    let items: [Item]

    init(vault: Vault, locale: Locale) {
        var builder = Builder()
        let profile = vault.profile
        let givenName = profile.givenName.trimmed
        let surnames = [profile.firstSurname, profile.secondSurname].joinedNonBlank(by: " ")

        builder.add("name.full", "Nombre completo", [givenName, surnames].joinedNonBlank(by: " "))
        builder.add("name.given", "Nombre de pila", givenName)
        builder.add("name.surnames", "Apellidos", surnames)
        builder.add("birthDate", "Fecha de nacimiento", profile.birthDate.map { Self.date($0, in: locale) } ?? "")
        builder.add("nationality", "Nacionalidad", Self.country(profile.nationality, in: locale))
        builder.add("idDocument", "DNI/NIE", profile.idDocument.trimmed)
        builder.addList("email", "Email", profile.emails.map { ($0.label, Item.Content.text($0.value.trimmed)) })
        builder.addList("phone", "Teléfono", profile.phones.map { ($0.label, Item.Content.text($0.value.trimmed)) })
        builder.addList("address", "Dirección", profile.addresses.map {
            ($0.name, Item.Content.lines(Self.lines(of: $0, in: locale), inline: ", "))
        })
        builder.addList("extra", nil, profile.extras.map { ($0.label, Item.Content.text($0.value.trimmed)) },
                        marksPrincipal: false)
        builder.addList("snippet", "Fragmento", vault.snippets.map { ($0.name, Item.Content.text($0.text)) },
                        marksPrincipal: false)
        items = Self.card(from: builder.items) + builder.items
    }

    /// «Pon aquí mis datos»: the principal data in one block, for a message or a free-text
    /// field. A single datum is offered on its own instead.
    private static func card(from items: [Item]) -> [Item] {
        let entries = [("", "name.full"), ("DNI/NIE: ", "idDocument"), ("Fecha de nacimiento: ", "birthDate"),
                       ("Nacionalidad: ", "nationality"), ("Email: ", "email.0"), ("Teléfono: ", "phone.0"),
                       ("Dirección: ", "address.0")]
        let lines = entries.compactMap { label, id in
            items.first { $0.id == id }.map { label + $0.text(for: .singleLine) }
        }
        guard lines.count > 1 else { return [] }
        return [Item(id: "card", name: "Ficha con todos mis datos", content: .lines(lines, inline: " · "))]
    }

    var isEmpty: Bool { items.isEmpty }

    func item(withID id: String) -> Item? {
        items.first { $0.id == id }
    }

    private static func date(_ iso: String, in locale: Locale) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: iso.trimmed) else { return iso.trimmed }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = parser.timeZone
        formatter.setLocalizedDateFormatFromTemplate("ddMMyyyy")
        return formatter.string(from: date)
    }

    private static func country(_ code: String, in locale: Locale) -> String {
        let code = code.trimmed
        return locale.localizedString(forRegionCode: code) ?? code
    }

    /// The mailing format of the address's own country (Contacts knows them all). A
    /// province spelled like its city is left out: «15003 A Coruña A Coruña».
    static func lines(of address: Address, in locale: Locale) -> [String] {
        let postal = CNMutablePostalAddress()
        let street = [address.street, address.number].joinedNonBlank(by: " ")
        postal.street = [street, address.extra.trimmed].joinedNonBlank(by: ", ")
        postal.postalCode = address.postalCode.trimmed
        postal.city = address.city.trimmed
        let repeatsCity = address.province.trimmed.compare(
            postal.city, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        postal.state = repeatsCity ? "" : address.province.trimmed
        postal.isoCountryCode = address.country.trimmed.lowercased()
        postal.country = country(address.country, in: locale)
        return CNPostalAddressFormatter.string(from: postal, style: .mailingAddress)
            .components(separatedBy: .newlines)
            .map(\.trimmed)
            .filter { !$0.isEmpty }
    }

    private struct Builder {
        var items: [Item] = []

        mutating func add(_ id: String, _ name: String, _ value: String) {
            guard !value.isEmpty else { return }
            items.append(Item(id: id, name: name, content: .text(value)))
        }

        /// The first filled row is the principal; it is marked only when there is a choice.
        mutating func addList(_ prefix: String, _ kind: String?, _ rows: [(label: String, content: Item.Content)],
                              marksPrincipal: Bool = true) {
            let filled = rows.filter { !$0.content.isBlank }
            for (index, row) in filled.enumerated() {
                let label = row.label.trimmed
                let number = filled.count > 1 ? " \(index + 1)" : ""
                var name = switch (kind, label.isEmpty) {
                case (let kind?, false): "\(kind) · \(label)"
                case (let kind?, true): kind + number
                case (nil, false): label
                case (nil, true): "Dato" + number
                }
                if marksPrincipal, index == 0, filled.count > 1 { name += " (principal)" }
                items.append(Item(id: "\(prefix).\(index)", name: name, content: row.content))
            }
        }
    }
}

private extension DataCatalog.Item.Content {
    var isBlank: Bool {
        switch self {
        case .text(let text): text.trimmed.isEmpty
        case .lines(let lines, _): lines.isEmpty
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

private extension Array where Element == String {
    func joinedNonBlank(by separator: String) -> String {
        map(\.trimmed).filter { !$0.isEmpty }.joined(separator: separator)
    }
}
