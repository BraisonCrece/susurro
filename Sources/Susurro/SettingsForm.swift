import Foundation

enum ClaudeConfigChoice: Hashable {
    case standard
    case dedicated
    case custom
}

/// What the settings window edits. Fields keep exactly what the user typed; `applied(to:)`
/// derives the config to save from them, so normalizing a value never rewrites a field
/// under the cursor.
struct SettingsForm: Equatable {
    var groqApiKey: String
    var openRouterApiKey: String
    var languages: [String]
    var useCursorContext: Bool
    var paragraphsInLongDictations: Bool
    var pauseMediaWhileListening: Bool
    var dictionary: [String]
    var transcriptionModel: String
    var cleanupPreset: CleanupPreset {
        didSet {
            guard cleanupPreset != oldValue, let target = cleanupPreset.configuration else { return }
            cleanupProvider = target.provider
            cleanupModel = target.model
            cleanupReasoningEffort = target.reasoningEffort
        }
    }
    var cleanupProvider: LLMProvider {
        didSet {
            guard cleanupProvider != oldValue else { return }
            let swapped = Self.model(cleanupModel, from: oldValue, to: cleanupProvider, \.defaultCleanupModel)
            let replacedWithDefault = swapped != cleanupModel
            cleanupModel = swapped
            if replacedWithDefault {
                cleanupReasoningEffort = cleanupProvider.defaultCleanupReasoningEffort
            } else if !cleanupProvider.supportsEffort(cleanupReasoningEffort) {
                cleanupReasoningEffort = nil
            }
        }
    }
    var cleanupModel: String
    var cleanupReasoningEffort: ReasoningEffort?
    var commandProvider: LLMProvider {
        didSet {
            guard commandProvider != oldValue else { return }
            let swapped = Self.model(commandModel, from: oldValue, to: commandProvider, \.defaultCommandModel)
            commandModel = swapped
            if !commandProvider.supportsEffort(commandReasoningEffort) {
                commandReasoningEffort = commandProvider.defaultCommandReasoningEffort
            }
        }
    }
    var commandModel: String
    var commandReasoningEffort: ReasoningEffort?
    var maxCommandSelection: Int?
    var claudeConfigDir: String
    var claudeBinaryPath: String
    var mcpServers: [String: MCPServerConfig]

    var claudeConfigChoice: ClaudeConfigChoice {
        let trimmed = claudeConfigDir.trimmed
        if trimmed.isEmpty { return .standard }
        let dedicated = Config.defaultDedicatedClaudeConfigDir.path
        if trimmed == dedicated || trimmed == "~/.config/susurro/claude" { return .dedicated }
        return .custom
    }

    init(_ config: Config) {
        groqApiKey = config.hasKey ? config.groqApiKey : ""
        openRouterApiKey = config.openRouterApiKey
        languages = config.languages
        useCursorContext = config.useCursorContext
        paragraphsInLongDictations = config.paragraphsInLongDictations
        pauseMediaWhileListening = config.pauseMediaWhileListening
        dictionary = config.dictionary
        transcriptionModel = config.transcriptionModel
        cleanupProvider = config.cleanupProvider
        cleanupModel = config.cleanupModel
        cleanupReasoningEffort = config.cleanupReasoningEffort
        cleanupPreset = CleanupPreset.matching(provider: config.cleanupProvider,
                                               model: config.cleanupModel,
                                               reasoningEffort: config.cleanupReasoningEffort)
        commandProvider = config.commandProvider
        commandModel = config.commandModel
        commandReasoningEffort = config.commandReasoningEffort
        maxCommandSelection = config.maxCommandSelectionCharacters
        claudeConfigDir = config.claudeConfigDir
        claudeBinaryPath = config.claudeBinaryPath
        mcpServers = config.mcpServers
    }

    /// The config to save over `saved`. Pasted keys lose the whitespace that would break the
    /// Authorization header, empty models go back to their defaults, and a change that would
    /// leave dictation without a key waits: an emptied Groq key keeps the saved one, and
    /// OpenRouter only takes over once it has a key.
    func applied(to saved: Config) -> Config {
        var config = saved
        let groqKey = groqApiKey.trimmed
        if !groqKey.isEmpty { config.groqApiKey = groqKey }
        let openRouterKey = openRouterApiKey.trimmed
        if !openRouterKey.isEmpty || (cleanupProvider != .openRouter && commandProvider != .openRouter) {
            config.openRouterApiKey = openRouterKey
        }
        config.languages = languages
        config.useCursorContext = useCursorContext
        config.paragraphsInLongDictations = paragraphsInLongDictations
        config.pauseMediaWhileListening = pauseMediaWhileListening
        config.dictionary = dictionary
        config.transcriptionModel = transcriptionModel.trimmed.nonEmpty ?? Config.defaultTranscriptionModel
        if cleanupProvider != .openRouter || config.hasOpenRouterKey {
            config.cleanupProvider = cleanupProvider
            let trimmedModel = cleanupModel.trimmed
            config.cleanupModel = trimmedModel.nonEmpty ?? cleanupProvider.defaultCleanupModel
            let desiredEffort = trimmedModel.isEmpty
                ? cleanupProvider.defaultCleanupReasoningEffort
                : cleanupReasoningEffort
            config.cleanupReasoningEffort = cleanupProvider.supportsEffort(desiredEffort) ? desiredEffort : nil
        }
        if commandProvider != .openRouter || config.hasOpenRouterKey {
            config.commandProvider = commandProvider
            let trimmedModel = commandModel.trimmed
            config.commandModel = trimmedModel.nonEmpty ?? commandProvider.defaultCommandModel
            let desiredEffort = trimmedModel.isEmpty
                ? commandProvider.defaultCommandReasoningEffort
                : commandReasoningEffort
            config.commandReasoningEffort = commandProvider.supportsEffort(desiredEffort) ? desiredEffort : nil
        }
        config.maxCommandSelectionCharacters = maxCommandSelection.flatMap { $0 > 0 ? $0 : nil }
        config.claudeConfigDir = claudeConfigDir.trimmed
        config.claudeBinaryPath = claudeBinaryPath.trimmed
        config.mcpServers = mcpServers
        return config
    }

    /// Typing waits for a pause before it is saved; a switch, a choice or a list edit is
    /// saved at once.
    func differsOnlyInText(from other: SettingsForm) -> Bool {
        var typed = other
        typed.groqApiKey = groqApiKey
        typed.openRouterApiKey = openRouterApiKey
        typed.transcriptionModel = transcriptionModel
        typed.cleanupModel = cleanupModel
        typed.commandModel = commandModel
        typed.claudeConfigDir = claudeConfigDir
        typed.claudeBinaryPath = claudeBinaryPath
        return typed == self
    }

    /// A model left at the old provider's default or curated list follows the provider;
    /// a custom model the user typed stays.
    private static func model(_ model: String, from old: LLMProvider, to new: LLMProvider,
                              _ defaultModel: KeyPath<LLMProvider, String>) -> String {
        guard old != new else { return model }
        let trimmed = model.trimmed
        if trimmed.isEmpty || trimmed == old[keyPath: defaultModel] || old.containsCuratedModel(trimmed) {
            return new[keyPath: defaultModel]
        }
        return model
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nonEmpty: String? { isEmpty ? nil : self }
}
