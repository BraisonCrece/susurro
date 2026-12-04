import AppKit
import KeyboardShortcuts
import SwiftUI

struct SettingsView: View {
    enum Tab: Hashable { case general, myData, snippets, dictionary, advanced }

    private let initial: Config
    private let initialVault: Vault?
    /// The vault comes back only when it changed, so an untouched form never rewrites the
    /// Keychain item.
    private let onSave: (Config, Vault?) -> Void
    private let onCancel: () -> Void

    @State private var tab: Tab
    /// nil when the Keychain could not be read: the tabs say so instead of offering an empty
    /// form whose save would wipe the user's data.
    @State private var vaultDraft: VaultDraft?
    @State private var groqApiKey: String
    @State private var openRouterApiKey: String
    @State private var languages: [String]
    @State private var transcriptionModel: String
    @State private var cleanupProvider: LLMProvider
    @State private var cleanupModel: String
    @State private var commandProvider: LLMProvider
    @State private var commandModel: String
    @State private var useCursorContext: Bool
    @State private var paragraphsInLongDictations: Bool
    @State private var dictionary: [String]
    @State private var pasteShortcut: KeyboardShortcuts.Shortcut?
    @State private var commandShortcut: KeyboardShortcuts.Shortcut?
    @State private var maxCommandSelection: String
    @State private var newTerm = ""
    @State private var selectedTerm: String?

    init(initial: Config,
         vault: Vault?,
         initialTab: Tab = .general,
         onSave: @escaping (Config, Vault?) -> Void,
         onCancel: @escaping () -> Void) {
        self.initial = initial
        self.initialVault = vault
        self.onSave = onSave
        self.onCancel = onCancel
        _tab = State(initialValue: initialTab)
        _vaultDraft = State(initialValue: vault.map { VaultDraft($0) })
        _groqApiKey = State(initialValue: initial.hasKey ? initial.groqApiKey : "")
        _openRouterApiKey = State(initialValue: initial.openRouterApiKey)
        _languages = State(initialValue: initial.languages)
        _transcriptionModel = State(initialValue: initial.transcriptionModel)
        _cleanupProvider = State(initialValue: initial.cleanupProvider)
        _cleanupModel = State(initialValue: initial.cleanupModel)
        _commandProvider = State(initialValue: initial.commandProvider)
        _commandModel = State(initialValue: initial.commandModel)
        _useCursorContext = State(initialValue: initial.useCursorContext)
        _paragraphsInLongDictations = State(initialValue: initial.paragraphsInLongDictations)
        _dictionary = State(initialValue: initial.dictionary)
        _pasteShortcut = State(initialValue: KeyboardShortcuts.getShortcut(for: .pasteLastDictation))
        _commandShortcut = State(initialValue: KeyboardShortcuts.getShortcut(for: .commandMode))
        _maxCommandSelection = State(initialValue: initial.maxCommandSelectionCharacters.map(String.init) ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $tab) {
                generalTab
                    .tabItem { Label("General", systemImage: "gearshape") }
                    .tag(Tab.general)
                vaultTab { MyDataSettings(draft: $0) }
                    .tabItem { Label("Mis datos", systemImage: "person.text.rectangle") }
                    .tag(Tab.myData)
                vaultTab { SnippetsSettings(snippets: $0.snippets) }
                    .tabItem { Label("Fragmentos", systemImage: "text.quote") }
                    .tag(Tab.snippets)
                dictionaryTab
                    .tabItem { Label("Diccionario", systemImage: "character.book.closed") }
                    .tag(Tab.dictionary)
                advancedTab
                    .tabItem { Label("Avanzado", systemImage: "slider.horizontal.3") }
                    .tag(Tab.advanced)
            }
            .padding([.top, .horizontal], 12)

            Divider()

            HStack {
                HStack(spacing: 6) {
                    Link("API key de Groq", destination: URL(string: "https://console.groq.com/keys")!)
                    Text("·").foregroundStyle(.secondary)
                    Link("OpenRouter", destination: URL(string: "https://openrouter.ai/keys")!)
                }
                .font(.caption)
                Spacer()
                Button("Cancelar", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Guardar", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedGroqKey.isEmpty || (usesOpenRouter && trimmedOpenRouterKey.isEmpty))
            }
            .padding(14)
        }
        .frame(width: 540, height: 600)
    }

    // MARK: - Tabs

    private var generalTab: some View {
        Form {
            Section {
                SecureField("API key de Groq", text: $groqApiKey)
                SecureField("API key de OpenRouter", text: $openRouterApiKey, prompt: Text("Opcional"))
            } footer: {
                Text("Groq se usa para transcribir voz y como proveedor por defecto. Añade una API key de OpenRouter si quieres usar otros modelos en Avanzado.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                ForEach(Array(languages.enumerated()), id: \.element) { index, code in
                    HStack {
                        Text("\(index + 1).")
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                        Text(DictationLanguage.name(for: code))
                        Spacer()
                        Button {
                            languages.removeAll { $0 == code }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                        .foregroundColor(.secondary)
                        .help("Quitar idioma")
                    }
                }
                .onMove { from, to in
                    languages.move(fromOffsets: from, toOffset: to)
                }

                if languages.isEmpty {
                    Text("Sin idiomas: detección automática pura.")
                        .foregroundColor(.secondary)
                }
                let available = DictationLanguage.catalog.filter { !languages.contains($0.code) }
                if !available.isEmpty {
                    Menu("Añadir idioma…") {
                        ForEach(available) { language in
                            Button(language.name) { languages.append(language.code) }
                        }
                    }
                }
            } header: {
                Text("Idiomas del dictado")
            } footer: {
                Text("En orden de preferencia — arrastra para reordenar. Lo dictado solo saldrá en estos idiomas; las confusiones (gallego escrito a la portuguesa) se corrigen solas.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section {
                Toggle("Contexto del cursor", isOn: $useCursorContext)
            } footer: {
                Text("Con el contexto activo, Susurro lee el texto junto al cursor para continuar frases con el espaciado y las mayúsculas correctos.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section {
                Toggle("Párrafos en dictados largos", isOn: $paragraphsInLongDictations)
            } footer: {
                Text("Un dictado largo llega en oraciones completas y en párrafos donde cambia la idea, con tus mismas palabras.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                KeyboardShortcuts.Recorder("Modo comando", shortcut: $commandShortcut)
            } footer: {
                Text("Transforma el texto seleccionado con tu voz. Mantén pulsado o haz un toque para manos libres; ⌥ izquierdo cancela.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                KeyboardShortcuts.Recorder("Pegar último dictado", shortcut: $pasteShortcut)
            } footer: {
                Text("Pega lo último que dictaste donde esté el cursor y lo deja en el portapapeles, por si se perdió porque ningún campo tenía el foco.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func vaultTab<Content: View>(@ViewBuilder _ content: (Binding<VaultDraft>) -> Content) -> some View {
        if let draft = Binding($vaultDraft) {
            content(draft)
        } else {
            UnreadableVaultView()
        }
    }

    private var dictionaryTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Términos que Susurro suele escribir mal: nombres propios, marcas, jerga. Se transcriben y se corrigen siempre con esta grafía exacta.")
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List(selection: $selectedTerm) {
                ForEach(dictionary, id: \.self) { term in
                    Text(term).tag(term)
                }
            }
            .listStyle(.bordered)

            HStack(spacing: 8) {
                TextField("Nuevo término (p. ej. Claude)", text: $newTerm)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addTerm)
                Button(action: addTerm) { Image(systemName: "plus") }
                    .disabled(trimmedNewTerm.isEmpty)
                    .help("Añadir término")
                Button(action: removeSelectedTerm) { Image(systemName: "minus") }
                    .disabled(selectedTerm == nil)
                    .help("Eliminar el término seleccionado")
            }
        }
        .padding(16)
    }

    private var advancedTab: some View {
        Form {
            Section {
                TextField("Modelo", text: $transcriptionModel)
            } header: {
                Text("Transcripción (Groq)")
            } footer: {
                Text("Whisper en Groq convierte tu voz en texto.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Picker("Proveedor", selection: $cleanupProvider) {
                    ForEach(LLMProvider.allCases, id: \.self) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .pickerStyle(.segmented)
                TextField("Modelo", text: $cleanupModel)
                if cleanupProvider == .openRouter && trimmedOpenRouterKey.isEmpty {
                    missingOpenRouterKeyRow
                }
            } header: {
                Text("Refinado de dictado")
            } footer: {
                Text("Limpia y puntúa lo que dictas. En Groq va muy rápido con \(Config.defaultCleanupModel).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .onChange(of: cleanupProvider) { oldValue, newValue in
                let trimmed = cleanupModel.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed == oldValue.defaultCleanupModel {
                    cleanupModel = newValue.defaultCleanupModel
                }
            }

            Section {
                Picker("Proveedor", selection: $commandProvider) {
                    ForEach(LLMProvider.allCases, id: \.self) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .pickerStyle(.segmented)
                TextField("Modelo", text: $commandModel)
                if commandProvider == .openRouter && trimmedOpenRouterKey.isEmpty {
                    missingOpenRouterKeyRow
                }
                TextField("Límite de selección (caracteres)", text: $maxCommandSelection, prompt: Text("Sin límite"))
            } header: {
                Text("Modo comando")
            } footer: {
                Text("Identificador del modelo (p. ej. \(Config.defaultOpenRouterModel) en OpenRouter). Deja el límite vacío para no limitar el tamaño del texto seleccionado.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .onChange(of: commandProvider) { oldValue, newValue in
                let trimmed = commandModel.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed == oldValue.defaultCommandModel {
                    commandModel = newValue.defaultCommandModel
                }
            }
        }
        .formStyle(.grouped)
    }

    private var missingOpenRouterKeyRow: some View {
        HStack {
            Label("Falta la API key de OpenRouter", systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
            Spacer()
            Button("Configurar") { tab = .general }
                .font(.caption)
        }
    }

    // MARK: - Actions

    /// Pasted keys often drag a trailing newline along; whitespace in the Authorization
    /// header makes every request fail.
    private var trimmedGroqKey: String {
        groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedOpenRouterKey: String {
        openRouterApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var usesOpenRouter: Bool {
        cleanupProvider == .openRouter || commandProvider == .openRouter
    }

    private var trimmedNewTerm: String {
        newTerm.trimmingCharacters(in: .whitespaces)
    }

    private func addTerm() {
        let term = trimmedNewTerm
        newTerm = ""
        guard !term.isEmpty, !dictionary.contains(term) else { return }
        dictionary.append(term)
    }

    private func removeSelectedTerm() {
        guard let selectedTerm else { return }
        dictionary.removeAll { $0 == selectedTerm }
        self.selectedTerm = nil
    }

    private func save() {
        KeyboardShortcuts.setShortcut(pasteShortcut, for: .pasteLastDictation)
        KeyboardShortcuts.setShortcut(commandShortcut, for: .commandMode)
        let trimmedTranscription = transcriptionModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCleanup = cleanupModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCommand = commandModel.trimmingCharacters(in: .whitespacesAndNewlines)
        var config = initial
        config.groqApiKey = trimmedGroqKey
        config.openRouterApiKey = trimmedOpenRouterKey
        config.languages = languages
        config.transcriptionModel = trimmedTranscription.isEmpty ? Config.defaultTranscriptionModel : trimmedTranscription
        config.cleanupProvider = cleanupProvider
        config.cleanupModel = trimmedCleanup.isEmpty ? cleanupProvider.defaultCleanupModel : trimmedCleanup
        config.commandProvider = commandProvider
        config.commandModel = trimmedCommand.isEmpty ? commandProvider.defaultCommandModel : trimmedCommand
        config.useCursorContext = useCursorContext
        config.paragraphsInLongDictations = paragraphsInLongDictations
        config.maxCommandSelectionCharacters = parsedMaxCommandSelection
        config.dictionary = dictionary
        let vault = vaultDraft?.vault
        onSave(config, vault == initialVault ? nil : vault)
    }

    private var parsedMaxCommandSelection: Int? {
        let trimmed = maxCommandSelection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed), value > 0 else { return nil }
        return value
    }
}

/// Hosts the SwiftUI settings form in a regular window; AppActivation flips the app out of
/// accessory mode while it is open so the fields can take keyboard focus.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    func show(config: Config, vault: Vault?, tab: SettingsView.Tab = .general,
              onSave: @escaping (Config, Vault?) -> Void) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = SettingsView(
            initial: config,
            vault: vault,
            initialTab: tab,
            onSave: { [weak self] updated, vault in onSave(updated, vault); self?.window?.close() },
            onCancel: { [weak self] in self?.window?.close() }
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Configuración de Susurro"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window
        AppActivation.windowDidOpen()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        AppActivation.windowDidClose()
    }
}
