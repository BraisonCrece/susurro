import Foundation
import Security

/// The `Vault` as one generic-password item in the login keychain. Its access list is
/// bound to the app's signature, so the stable «Susurro» identity reads it without asking
/// after an update; ad-hoc development builds may prompt.
struct KeychainVault {
    struct Failure: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            SecCopyErrorMessageString(status, nil) as String? ?? "Llavero: error \(status)"
        }
    }

    private static let service = "com.local.susurro"
    private static let account = "mis-datos"

    func load() throws -> Vault {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return Vault() }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode(Vault.self, from: data)
    }

    func save(_ vault: Vault) throws {
        let data = try JSONEncoder().encode(vault)
        var status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var new = item
            new[kSecValueData as String] = data
            new[kSecAttrLabel as String] = "Susurro · Mis datos"
            status = SecItemAdd(new as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    private var item: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account]
    }
}
