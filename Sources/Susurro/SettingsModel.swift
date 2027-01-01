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

/// Live status of the Claude Code CLI session shown in Settings › Modelos.
enum ClaudeAuthState: Equatable {
    case checking
    case binaryMissing
    case signedOut
    case signingIn
    case signedIn(ClaudeAuthStatus)
    case error(String)
}

/// Injectable Claude Code & MCP operations for Settings, so unit tests never spawn real CLI processes.
struct ClaudeCodeService: Sendable {
    var checkAuth: @Sendable (Config) async -> ClaudeAuthCheck
    var signIn: @Sendable (Config) async throws -> ClaudeAuthStatus
    var signOut: @Sendable (Config) async throws -> Void
    var listMCPServers: @Sendable (Config) -> [String]
    var listAPIMCPServers: @Sendable (Config) -> [String]
    var hasMLogBinary: @Sendable () -> Bool
    var resolveMLogConfig: @Sendable () -> MCPServerConfig?
    var connectMLog: @Sendable (Config) async throws -> Void

    init(checkAuth: @escaping @Sendable (Config) async -> ClaudeAuthCheck,
         signIn: @escaping @Sendable (Config) async throws -> ClaudeAuthStatus,
         signOut: @escaping @Sendable (Config) async throws -> Void,
         listMCPServers: @escaping @Sendable (Config) -> [String],
         listAPIMCPServers: (@Sendable (Config) -> [String])? = nil,
         hasMLogBinary: @escaping @Sendable () -> Bool,
         resolveMLogConfig: (@Sendable () -> MCPServerConfig?)? = nil,
         connectMLog: @escaping @Sendable (Config) async throws -> Void) {
        self.checkAuth = checkAuth
        self.signIn = signIn
        self.signOut = signOut
        self.listMCPServers = listMCPServers
        self.listAPIMCPServers = listAPIMCPServers ?? { $0.mcpServers.keys.sorted() }
        self.hasMLogBinary = hasMLogBinary
        self.resolveMLogConfig = resolveMLogConfig ?? { nil }
        self.connectMLog = connectMLog
    }

    static let live = ClaudeCodeService(
        checkAuth: { config in await ClaudeCodeClient.checkAuthStatus(config: config) },
        signIn: { config in try await ClaudeCodeClient.signIn(config: config) },
        signOut: { config in try await ClaudeCodeClient.signOut(config: config) },
        listMCPServers: { config in
            ClaudeCodeCLI.readMCPServerNames(configDir: ClaudeCodeCLI.expandedConfigDir(config.claudeConfigDir))
        },
        listAPIMCPServers: { config in MCPServerStore.serverNames(for: config) },
        hasMLogBinary: { ClaudeCodeCLI.resolveMLogBinary() != nil },
        resolveMLogConfig: { MCPServerStore.mlogConfig() },
        connectMLog: { config in try await ClaudeCodeClient.connectMLog(config: config) }
    )

    static let noop = ClaudeCodeService(
        checkAuth: { _ in .signedOut },
        signIn: { _ in throw ClaudeCodeError.notLoggedIn },
        signOut: { _ in },
        listMCPServers: { _ in [] },
        listAPIMCPServers: { $0.mcpServers.keys.sorted() },
        hasMLogBinary: { false },
        resolveMLogConfig: { nil },
        connectMLog: { _ in }
    )
}

/// Settings apply as they change, with no Save button: a switch or a list edit is saved at
/// once, typing after a short pause, and whatever is pending when the window closes. The
/// vault reaches the Keychain only when it changed, and never when it could not be read.
@MainActor
@Observable
final class SettingsModel {
    var section: SettingsSection {
        didSet {
            if section == .models {
                refreshAPIMCPServers()
                if usesClaudeCode {
                    refreshClaudeStatus()
                }
            }
        }
    }
    var form: SettingsForm {
        didSet {
            guard form != oldValue else { return }
            let claudeChanged = form.claudeConfigDir != oldValue.claudeConfigDir
                || form.claudeBinaryPath != oldValue.claudeBinaryPath
                || (usesClaudeCode && !(oldValue.cleanupProvider == .claudeCode || oldValue.commandProvider == .claudeCode))
            if form.differsOnlyInText(from: oldValue) { scheduleSave() } else { flush() }
            if form.mcpServers != oldValue.mcpServers
                || form.claudeConfigDir != oldValue.claudeConfigDir
                || form.commandProvider != oldValue.commandProvider {
                refreshAPIMCPServers()
            }
            if claudeChanged, usesClaudeCode {
                refreshClaudeStatus()
            }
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
    private(set) var claudeAuth: ClaudeAuthState = .checking
    private(set) var claudeMCPServers: [String] = []
    private(set) var apiMCPServers: [String] = []
    private(set) var claudeActionError: String?
    private(set) var isConnectingMLog = false
    let mlogBinaryAvailable: Bool

    var usesClaudeCode: Bool {
        form.cleanupProvider == .claudeCode || form.commandProvider == .claudeCode
    }

    @ObservationIgnored private var savedVault: Vault?
    @ObservationIgnored private let delay: Duration
    @ObservationIgnored private let saveConfig: (Config) -> Void
    @ObservationIgnored private let saveVault: (Vault) throws -> Void
    @ObservationIgnored private let loadVault: () -> Vault?
    @ObservationIgnored private let claudeService: ClaudeCodeService
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var claudeStatusTask: Task<Void, Never>?
    @ObservationIgnored private var claudeAuthTask: Task<Void, Never>?

    init(config: Config, vault: Vault?, section: SettingsSection, delay: Duration = .milliseconds(800),
         claudeService: ClaudeCodeService = .live,
         saveConfig: @escaping (Config) -> Void,
         saveVault: @escaping (Vault) throws -> Void,
         loadVault: @escaping () -> Vault?) {
        self.section = section
        form = SettingsForm(config)
        vaultDraft = vault.map { VaultDraft($0) }
        savedConfig = config
        savedVault = vault
        self.delay = delay
        self.claudeService = claudeService
        self.mlogBinaryAvailable = claudeService.hasMLogBinary()
        self.saveConfig = saveConfig
        self.saveVault = saveVault
        self.loadVault = loadVault
        self.apiMCPServers = claudeService.listAPIMCPServers(config)
        if section == .models, usesClaudeCode {
            refreshClaudeStatus()
        }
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

    // MARK: - Claude Code account & MCP actions

    func selectClaudeConfigChoice(_ choice: ClaudeConfigChoice) {
        switch choice {
        case .standard:
            form.claudeConfigDir = ""
        case .dedicated:
            let dir = Config.defaultDedicatedClaudeConfigDir
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            form.claudeConfigDir = dir.path
        case .custom:
            break
        }
        flush()
        refreshClaudeStatus()
    }

    func chooseClaudeConfigFolder(_ url: URL) {
        form.claudeConfigDir = url.path
        flush()
        refreshClaudeStatus()
    }

    func refreshClaudeStatus() {
        claudeStatusTask?.cancel()
        claudeActionError = nil
        let effective = form.applied(to: savedConfig)
        claudeMCPServers = claudeService.listMCPServers(effective)
        if claudeAuth != .signingIn {
            claudeAuth = .checking
        }
        let service = claudeService
        claudeStatusTask = Task { @MainActor [weak self] in
            let check = await service.checkAuth(effective)
            guard !Task.isCancelled, let self, self.claudeAuth != .signingIn else { return }
            switch check {
            case .binaryMissing: self.claudeAuth = .binaryMissing
            case .signedIn(let status): self.claudeAuth = .signedIn(status)
            case .signedOut: self.claudeAuth = .signedOut
            case .error(let message): self.claudeAuth = .error(message)
            }
            self.claudeMCPServers = service.listMCPServers(effective)
        }
    }

    func signInClaude() {
        claudeStatusTask?.cancel()
        claudeAuthTask?.cancel()
        claudeActionError = nil
        claudeAuth = .signingIn
        let effective = form.applied(to: savedConfig)
        let service = claudeService
        claudeAuthTask = Task { @MainActor [weak self] in
            do {
                let status = try await service.signIn(effective)
                guard !Task.isCancelled, let self else { return }
                self.claudeAuth = .signedIn(status)
                self.claudeMCPServers = service.listMCPServers(effective)
            } catch is CancellationError {
                self?.refreshClaudeStatus()
            } catch {
                guard let self else { return }
                self.claudeAuth = .error(error.localizedDescription)
            }
        }
    }

    func cancelClaudeSignIn() {
        claudeAuthTask?.cancel()
        claudeAuthTask = nil
        claudeAuth = .checking
        refreshClaudeStatus()
    }

    func signOutClaude() {
        claudeAuthTask?.cancel()
        claudeActionError = nil
        let effective = form.applied(to: savedConfig)
        let service = claudeService
        claudeAuthTask = Task { @MainActor [weak self] in
            do {
                try await service.signOut(effective)
                guard !Task.isCancelled, let self else { return }
                self.claudeAuth = .signedOut
            } catch is CancellationError {
                return
            } catch {
                self?.claudeActionError = error.localizedDescription
            }
        }
    }

    func refreshAPIMCPServers() {
        let effective = form.applied(to: savedConfig)
        apiMCPServers = claudeService.listAPIMCPServers(effective)
    }

    func connectMLogForAPI() {
        guard let mlog = claudeService.resolveMLogConfig() else { return }
        form.mcpServers["mlog"] = mlog
    }

    func connectMLogToClaude() {
        guard !isConnectingMLog else { return }
        claudeActionError = nil
        isConnectingMLog = true
        let effective = form.applied(to: savedConfig)
        let service = claudeService
        Task { @MainActor [weak self] in
            defer { self?.isConnectingMLog = false }
            do {
                try await service.connectMLog(effective)
                guard let self else { return }
                self.claudeMCPServers = service.listMCPServers(effective)
                self.apiMCPServers = service.listAPIMCPServers(effective)
            } catch {
                self?.claudeActionError = error.localizedDescription
            }
        }
    }

    func cancelBackgroundWork() {
        claudeStatusTask?.cancel()
        claudeStatusTask = nil
        claudeAuthTask?.cancel()
        claudeAuthTask = nil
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
