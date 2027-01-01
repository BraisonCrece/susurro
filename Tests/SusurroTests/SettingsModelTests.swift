import XCTest
@testable import Susurro

@MainActor
final class SettingsModelTests: XCTestCase {
    private struct KeychainDown: Error {}

    private let config = Config(groqApiKey: "gsk_saved", transcriptionModel: "whisper-large-v3",
                                cleanupModel: Config.defaultCleanupModel, languages: ["es"],
                                systemPrompt: "", useCursorContext: true, paragraphsInLongDictations: true,
                                dictionary: [], corrections: [:], technicalApps: [])
    private let vault = Vault(profile: Profile(givenName: "Brais"), snippets: [Snippet(name: "Firma", text: "Brais")])

    private var savedConfigs: [Config] = []
    private var savedVaults: [Vault] = []
    private var keychainDown = false

    private func makeModel(vault: Vault?, delay: Duration = .seconds(60),
                           claudeService: ClaudeCodeService = .noop) -> SettingsModel {
        SettingsModel(config: config, vault: vault, section: .general, delay: delay,
                      claudeService: claudeService,
                      saveConfig: { [unowned self] in savedConfigs.append($0) },
                      saveVault: { [unowned self] in
                          if keychainDown { throw KeychainDown() }
                          savedVaults.append($0)
                      },
                      loadVault: { [unowned self] in vault ?? self.vault })
    }

    func testAToggleSavesAtOnce() {
        let model = makeModel(vault: vault)
        model.form.useCursorContext = false
        XCTAssertEqual(savedConfigs.map(\.useCursorContext), [false])
    }

    func testTypingWaitsForAPauseOrForTheWindowToClose() {
        let model = makeModel(vault: vault)
        model.form.transcriptionModel = "whisper-large-v3-turbo"
        XCTAssertTrue(savedConfigs.isEmpty)
        model.flush()
        XCTAssertEqual(savedConfigs.map(\.transcriptionModel), ["whisper-large-v3-turbo"])
    }

    func testTypingSavesOnItsOwnAfterAPause() async throws {
        let model = makeModel(vault: vault, delay: .milliseconds(20))
        model.form.transcriptionModel = "whisper-large-v3-turbo"
        model.vaultDraft?.givenName = "Xoán"
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(savedConfigs.map(\.transcriptionModel), ["whisper-large-v3-turbo"])
        XCTAssertEqual(savedVaults.map(\.profile.givenName), ["Xoán"])
    }

    func testNothingIsWrittenWhenNothingChanged() {
        let model = makeModel(vault: vault)
        model.form.groqApiKey = "gsk_saved"
        model.vaultDraft?.givenName = "Brais"
        model.vaultDraft?.emails.append(VaultDraft.Row())
        model.flush()
        XCTAssertTrue(savedConfigs.isEmpty)
        XCTAssertTrue(savedVaults.isEmpty)
    }

    func testAChangedVaultIsWrittenOnce() {
        let model = makeModel(vault: vault)
        model.vaultDraft?.givenName = "Xoán"
        model.flush()
        model.flush()
        XCTAssertEqual(savedVaults.map(\.profile.givenName), ["Xoán"])
    }

    func testAnUnreadableVaultIsNeverWritten() {
        let model = makeModel(vault: nil)
        XCTAssertNil(model.vaultDraft)
        model.form.useCursorContext = false
        model.flush()
        XCTAssertTrue(savedVaults.isEmpty)
    }

    func testAFailedKeychainWriteIsShownAndRetried() {
        let model = makeModel(vault: vault)
        keychainDown = true
        model.vaultDraft?.givenName = "Xoán"
        model.flush()
        XCTAssertTrue(model.vaultSaveFailed)
        XCTAssertTrue(savedVaults.isEmpty)

        keychainDown = false
        model.flush()
        XCTAssertFalse(model.vaultSaveFailed)
        XCTAssertEqual(savedVaults.map(\.profile.givenName), ["Xoán"])
    }

    func testRetryingTheKeychainReadLoadsTheVaultWithoutWritingIt() {
        let model = makeModel(vault: nil)
        model.retryVaultRead()
        XCTAssertEqual(model.vaultDraft?.givenName, "Brais")
        model.flush()
        XCTAssertTrue(savedVaults.isEmpty)
    }

    func testEachChangeAppliesToTheLastSavedConfig() {
        let model = makeModel(vault: vault)
        model.form.languages = ["es", "gl"]
        model.form.paragraphsInLongDictations = false
        XCTAssertEqual(savedConfigs.last?.languages, ["es", "gl"])
        XCTAssertEqual(savedConfigs.last?.paragraphsInLongDictations, false)
        XCTAssertEqual(model.savedConfig, savedConfigs.last)
    }

    func testTheLastViewedSectionIsRemembered() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "SettingsModelTests"))
        defer { defaults.removePersistentDomain(forName: "SettingsModelTests") }
        XCTAssertEqual(SettingsSection.lastViewed(in: defaults), .general)
        SettingsSection.snippets.remember(in: defaults)
        XCTAssertEqual(SettingsSection.lastViewed(in: defaults), .snippets)
    }

    func testClaudeCodeAuthAndConnectMLogUpdateObservableState() async throws {
        let signedInStatus = ClaudeAuthStatus(loggedIn: true, email: "brais@personal.example",
                                              orgName: nil, subscriptionType: "max",
                                              authMethod: "claude.ai", configDirectory: nil)
        let connected = LockedFlag()
        let service = ClaudeCodeService(
            checkAuth: { _ in .signedOut },
            signIn: { _ in signedInStatus },
            signOut: { _ in },
            listMCPServers: { _ in connected.value ? ["mlog"] : [] },
            hasMLogBinary: { true },
            connectMLog: { _ in connected.value = true }
        )

        let model = makeModel(vault: vault, claudeService: service)
        model.form.commandProvider = .claudeCode
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.claudeAuth, .signedOut)
        XCTAssertEqual(model.claudeMCPServers, [])

        model.signInClaude()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.claudeAuth, .signedIn(signedInStatus))

        model.connectMLogToClaude()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.claudeMCPServers, ["mlog"])

        model.signOutClaude()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(model.claudeAuth, .signedOut)
    }

    func testConnectMLogForAPISavesConfigAndRefreshesAPIMCPServers() {
        let mlog = MCPServerConfig(type: "stdio", command: "/usr/local/bin/mlog", args: ["mcp"])
        let service = ClaudeCodeService(
            checkAuth: { _ in .signedOut },
            signIn: { _ in throw ClaudeCodeError.notLoggedIn },
            signOut: { _ in },
            listMCPServers: { _ in [] },
            listAPIMCPServers: { $0.mcpServers.keys.sorted() },
            hasMLogBinary: { true },
            resolveMLogConfig: { mlog },
            connectMLog: { _ in }
        )

        let model = makeModel(vault: vault, claudeService: service)
        XCTAssertEqual(model.apiMCPServers, [])

        model.connectMLogForAPI()
        XCTAssertEqual(model.apiMCPServers, ["mlog"])
        XCTAssertEqual(savedConfigs.last?.mcpServers, ["mlog": mlog])
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return storage }
        set { lock.lock(); defer { lock.unlock() }; storage = newValue }
    }
}
