import AppKit
import XCTest
@testable import Susurro

@MainActor
final class SettingsWindowTests: XCTestCase {
    private let baseConfig = Config(
        groqApiKey: "gsk_saved",
        openRouterApiKey: "sk-or-saved",
        transcriptionModel: Config.defaultTranscriptionModel,
        cleanupModel: Config.defaultCleanupModel,
        languages: ["es", "en"],
        systemPrompt: Config.defaultSystemPrompt,
        useCursorContext: true,
        paragraphsInLongDictations: true,
        dictionary: [],
        corrections: [:],
        technicalApps: []
    )

    func testModelsPopUpsWorkAfterSwitchingFromGeneralAndSelectingGeminiSavesImmediately() throws {
        var savedConfigs: [Config] = []
        let model = SettingsModel(
            config: baseConfig,
            vault: nil,
            section: .general,
            claudeService: .noop,
            saveConfig: { savedConfigs.append($0) },
            saveVault: { _ in },
            loadVault: { nil }
        )
        let controller = SettingsWindowController()
        let window = controller.makeWindow(for: model)
        defer { window.close() }
        window.orderBack(nil)
        pumpRunLoop()

        model.section = .models
        pumpRunLoop()

        let popUps = findPopUps(in: try XCTUnwrap(window.contentView))
        XCTAssertEqual(popUps.count, 4)

        let perfil = try XCTUnwrap(popUps.first { $0.accessibilityLabel() == "Perfil" })
        XCTAssertEqual(perfil.itemArray.map { $0.isSeparatorItem ? "---" : $0.title }, [
            CleanupPreset.qwenGroq.title,
            CleanupPreset.geminiOpenRouter.title,
            "---",
            CleanupPreset.custom.title,
        ])

        perfil.selectItem(at: 1)
        perfil.sendAction(perfil.action, to: perfil.target)

        let saved = try XCTUnwrap(savedConfigs.last)
        XCTAssertEqual(saved.cleanupProvider, .openRouter)
        XCTAssertEqual(saved.cleanupModel, Config.defaultOpenRouterCleanupModel)
        XCTAssertEqual(saved.cleanupReasoningEffort, .minimal)
    }

    func testCustomPresetRevealsWorkingProviderAndReasoningPopUps() throws {
        var savedConfigs: [Config] = []
        let model = SettingsModel(
            config: baseConfig,
            vault: nil,
            section: .models,
            claudeService: .noop,
            saveConfig: { savedConfigs.append($0) },
            saveVault: { _ in },
            loadVault: { nil }
        )
        let controller = SettingsWindowController()
        let window = controller.makeWindow(for: model)
        defer { window.close() }
        window.orderBack(nil)
        pumpRunLoop()

        let perfil = try XCTUnwrap(findPopUps(in: try XCTUnwrap(window.contentView))
            .first { $0.accessibilityLabel() == "Perfil" })
        perfil.selectItem(at: 3) // Personalizado…
        perfil.sendAction(perfil.action, to: perfil.target)
        pumpRunLoop()

        let popUps = findPopUps(in: try XCTUnwrap(window.contentView))
        XCTAssertEqual(popUps.count, 7)

        let reasoning = try XCTUnwrap(popUps.first { $0.accessibilityLabel() == "Razonamiento" })
        reasoning.selectItem(at: 2) // Bajo
        reasoning.sendAction(reasoning.action, to: reasoning.target)
        XCTAssertEqual(savedConfigs.last?.cleanupReasoningEffort, .low)

        reasoning.selectItem(at: 0) // Por defecto del modelo
        reasoning.sendAction(reasoning.action, to: reasoning.target)
        XCTAssertNil(savedConfigs.last?.cleanupReasoningEffort)
    }

    func testSelectingClaudeCodeInCommandModeRevealsClaudeConfigPopUp() throws {
        var savedConfigs: [Config] = []
        let model = SettingsModel(
            config: baseConfig,
            vault: nil,
            section: .models,
            claudeService: .noop,
            saveConfig: { savedConfigs.append($0) },
            saveVault: { _ in },
            loadVault: { nil }
        )
        let controller = SettingsWindowController()
        let window = controller.makeWindow(for: model)
        defer { window.close() }
        window.orderBack(nil)
        pumpRunLoop()

        let provider = try XCTUnwrap(findPopUps(in: try XCTUnwrap(window.contentView))
            .first { $0.accessibilityLabel() == "Proveedor" })
        XCTAssertEqual(provider.itemArray.map(\.title), ["Groq", "OpenRouter", "Claude Code"])
        provider.selectItem(at: 2)
        provider.sendAction(provider.action, to: provider.target)
        pumpRunLoop()

        XCTAssertEqual(savedConfigs.last?.commandProvider, .claudeCode)
        XCTAssertEqual(savedConfigs.last?.commandModel, Config.defaultClaudeCodeCommandModel)
        let popUps = findPopUps(in: try XCTUnwrap(window.contentView))
        XCTAssertNotNil(popUps.first { $0.accessibilityLabel() == "Configuración de Claude Code" })

        let modelPopUp = try XCTUnwrap(popUps.first { $0.accessibilityLabel() == "Modelo de Modo comando" })
        XCTAssertEqual(modelPopUp.itemArray.map { $0.isSeparatorItem ? "---" : $0.title }, [
            "Claude Haiku", "Claude Sonnet", "Claude Opus", "Claude Fable", "---", "Personalizado…",
        ])
        modelPopUp.selectItem(at: 2) // Claude Opus
        modelPopUp.sendAction(modelPopUp.action, to: modelPopUp.target)
        XCTAssertEqual(savedConfigs.last?.commandModel, "opus")

        let effortPopUp = try XCTUnwrap(popUps.first { $0.accessibilityLabel() == "Razonamiento de Modo comando" })
        XCTAssertEqual(effortPopUp.itemArray.map(\.title), [
            "Por defecto del modelo", "Bajo", "Medio", "Alto", "Muy alto", "Máximo",
        ])
        effortPopUp.selectItem(at: 3) // Alto
        effortPopUp.sendAction(effortPopUp.action, to: effortPopUp.target)
        XCTAssertEqual(savedConfigs.last?.commandReasoningEffort, .high)
    }

    func testSettingsWindowConfiguresManagedNonFullScreenBehavior() {
        let model = SettingsModel(
            config: baseConfig,
            vault: nil,
            section: .models,
            saveConfig: { _ in },
            saveVault: { _ in },
            loadVault: { nil }
        )
        let controller = SettingsWindowController()
        let window = controller.makeWindow(for: model)
        defer { window.close() }

        let behavior = window.collectionBehavior
        XCTAssertTrue(behavior.contains(.managed))
        XCTAssertTrue(behavior.contains(.participatesInCycle))
        XCTAssertTrue(behavior.contains(.fullScreenNone))
        XCTAssertTrue(behavior.contains(.fullScreenDisallowsTiling))
        XCTAssertFalse(behavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(behavior.contains(.canJoinAllSpaces))
        XCTAssertFalse(behavior.contains(.canJoinAllApplications))
        XCTAssertFalse(behavior.contains(.moveToActiveSpace))
    }

    func testBringToFrontReturnsFalseWhenClosedAndAfterWindowCloses() {
        let model = SettingsModel(
            config: baseConfig,
            vault: nil,
            section: .general,
            saveConfig: { _ in },
            saveVault: { _ in },
            loadVault: { nil }
        )
        let controller = SettingsWindowController()
        XCTAssertFalse(controller.bringToFront(on: .models))

        let window = controller.makeWindow(for: model)
        window.close()
        XCTAssertFalse(controller.bringToFront(on: .models))
    }

    private func findPopUps(in view: NSView) -> [NSPopUpButton] {
        var found: [NSPopUpButton] = []
        if let popUp = view as? NSPopUpButton { found.append(popUp) }
        for subview in view.subviews {
            found.append(contentsOf: findPopUps(in: subview))
        }
        return found
    }

    private func pumpRunLoop() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    }
}
