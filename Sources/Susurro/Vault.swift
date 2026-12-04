import Foundation

/// Everything the user saved to insert by voice: their personal data and their snippets.
/// It lives in the Keychain (`KeychainVault`), never in config.json, and its values never
/// reach the language model — only the names `DataCatalog` gives them.
struct Vault: Codable, Equatable {
    var profile = Profile()
    var snippets: [Snippet] = []
}

/// Lists are ordered by preference: the first row is the principal one, used when the user
/// does not say which.
struct Profile: Codable, Equatable {
    var givenName = ""
    var firstSurname = ""
    var secondSurname = ""
    /// ISO 8601 calendar date, yyyy-MM-dd.
    var birthDate: String?
    /// ISO region code (ES, DE…).
    var nationality = ""
    var idDocument = ""
    var emails: [LabeledValue] = []
    var phones: [LabeledValue] = []
    var addresses: [Address] = []
    var extras: [LabeledValue] = []
}

struct LabeledValue: Codable, Equatable {
    var label: String
    var value: String
}

struct Address: Codable, Equatable {
    /// The user's own name for it: «Mi casa», «Casa de mi madre», «Residencia fiscal».
    var name: String
    var street = ""
    var number = ""
    /// Floor, door…
    var extra = ""
    var postalCode = ""
    var city = ""
    var province = ""
    /// ISO region code.
    var country = ""
}

struct Snippet: Codable, Equatable {
    var name: String
    var text: String
}

// Every key is optional on disk so data saved by an older build keeps loading after a
// field is added. The decoders live in extensions to keep the memberwise initializers.

extension Vault {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        profile = try container.value(for: .profile, or: Profile())
        snippets = try container.value(for: .snippets, or: [])
    }
}

extension Profile {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        givenName = try container.value(for: .givenName, or: "")
        firstSurname = try container.value(for: .firstSurname, or: "")
        secondSurname = try container.value(for: .secondSurname, or: "")
        birthDate = try container.decodeIfPresent(String.self, forKey: .birthDate)
        nationality = try container.value(for: .nationality, or: "")
        idDocument = try container.value(for: .idDocument, or: "")
        emails = try container.value(for: .emails, or: [])
        phones = try container.value(for: .phones, or: [])
        addresses = try container.value(for: .addresses, or: [])
        extras = try container.value(for: .extras, or: [])
    }
}

extension LabeledValue {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.value(for: .label, or: "")
        value = try container.value(for: .value, or: "")
    }
}

extension Address {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.value(for: .name, or: "")
        street = try container.value(for: .street, or: "")
        number = try container.value(for: .number, or: "")
        extra = try container.value(for: .extra, or: "")
        postalCode = try container.value(for: .postalCode, or: "")
        city = try container.value(for: .city, or: "")
        province = try container.value(for: .province, or: "")
        country = try container.value(for: .country, or: "")
    }
}

extension Snippet {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.value(for: .name, or: "")
        text = try container.value(for: .text, or: "")
    }
}

private extension KeyedDecodingContainer {
    func value<T: Decodable>(for key: Key, or fallback: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback
    }
}
