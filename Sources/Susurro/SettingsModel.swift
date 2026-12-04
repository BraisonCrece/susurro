import Foundation
import Observation

/// The panes of the settings window, in toolbar order.
enum SettingsSection: String, CaseIterable, Identifiable {
    case general, dictionary, myData, snippets, models

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .dictionary: "Diccionario"
        case .myData: "Mis datos"
        case .snippets: "Fragmentos"
        case .models: "Modelos"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .dictionary: "character.book.closed"
        case .myData: "person.text.rectangle"
        case .snippets: "text.quote"
        case .models: "cpu"
        }
    }

    private static let defaultsKey = "settingsSection"

    /// Settings reopen on the pane used last.
    static func lastViewed(in defaults: UserDefaults = .standard) -> SettingsSection {
        defaults.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .general
    }

    func remember(in defaults: UserDefaults = .standard) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// Settings apply as they change, with no Save button: a switch or a list edit is saved at
/// once, typing after a short pause, and whatever is pending when the window closes. The
/// vault reaches the Keychain only when it changed, and never when it could not be read.
@MainActor
@Observable
final class SettingsModel {
    var section: SettingsSection
    var form: SettingsForm {
        didSet {
            guard form != oldValue else { return }
            if form.differsOnlyInText(from: oldValue) { scheduleSave() } else { flush() }
        }
    }
    /// nil when the Keychain could not be read: the vault panes say so instead of offering
    /// an empty form that would overwrite the user's data.
    var vaultDraft: VaultDraft? {
        didSet { scheduleSave() }
    }
    private(set) var savedConfig: Config
    /// The last Keychain write failed; the next change or closing the window tries again.
    private(set) var vaultSaveFailed = false

    @ObservationIgnored private var savedVault: Vault?
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let saveConfig: (Config) -> Void
    @ObservationIgnored private let saveVault: (Vault) throws -> Void
    @ObservationIgnored private let loadVault: () -> Vault?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?

    init(config: Config, vault: Vault?, section: SettingsSection, delay: Duration = .milliseconds(800),
         saveConfig: @escaping (Config) -> Void,
         saveVault: @escaping (Vault) throws -> Void,
         loadVault: @escaping () -> Vault?) {
        self.section = section
        form = SettingsForm(config)
        vaultDraft = vault.map { VaultDraft($0) }
        savedConfig = config
        savedVault = vault
        self.delay = delay
        self.saveConfig = saveConfig
        self.saveVault = saveVault
        self.loadVault = loadVault
    }

    func flush() {
        pendingSave?.cancel()
        pendingSave = nil

        let config = form.applied(to: savedConfig)
        if config != savedConfig {
            saveConfig(config)
            savedConfig = config
        }

        guard let vault = vaultDraft?.vault, vault != savedVault else { return }
        do {
            try saveVault(vault)
            savedVault = vault
            vaultSaveFailed = false
        } catch {
            vaultSaveFailed = true
        }
    }

    func retryVaultRead() {
        guard vaultDraft == nil, let vault = loadVault() else { return }
        savedVault = vault
        vaultDraft = VaultDraft(vault)
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }
}
