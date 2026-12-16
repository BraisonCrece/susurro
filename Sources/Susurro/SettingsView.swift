import KeyboardShortcuts
import SwiftUI

/// The settings window's content: the pane chosen in the toolbar, as tall as it needs up to
/// `maxPaneHeight`, past which it scrolls.
struct SettingsView: View {
    @Bindable var model: SettingsModel
    let maxPaneHeight: CGFloat

    var body: some View {
        pane
            .frame(width: 600)
            .frame(maxHeight: maxPaneHeight)
    }

    @ViewBuilder
    private var pane: some View {
        switch model.section {
        case .general:
            GeneralSettings(form: $model.form)
        case .dictionary:
            DictionarySettings(terms: $model.form.dictionary)
        case .myData:
            vaultPane { MyDataSettings(draft: $0, saveFailed: model.vaultSaveFailed) }
        case .snippets:
            vaultPane { SnippetsSettings(snippets: $0.snippets, saveFailed: model.vaultSaveFailed) }
        case .models:
            ModelsSettings(form: $model.form, saved: model.savedConfig)
        }
    }

    @ViewBuilder
    private func vaultPane<Content: View>(@ViewBuilder _ content: (Binding<VaultDraft>) -> Content) -> some View {
        if let draft = Binding($model.vaultDraft) {
            content(draft)
        } else {
            UnreadableVaultView(retry: model.retryVaultRead)
        }
    }
}

/// Settings › General: how dictation writes and the keys that start it.
struct GeneralSettings: View {
    @Binding var form: SettingsForm

    var body: some View {
        Form {
            LanguagesSection(languages: $form.languages)

            Section("Texto") {
                Toggle(isOn: $form.useCursorContext) {
                    Text("Contexto del cursor")
                    Text("Lee el texto junto al cursor para seguir la frase con el espaciado y las mayúsculas correctos")
                }
                Toggle(isOn: $form.paragraphsInLongDictations) {
                    Text("Párrafos en dictados largos")
                    Text("Ordena un dictado largo en oraciones y párrafos, con tus mismas palabras")
                }
            }

            Section("Sonido") {
                Toggle(isOn: $form.pauseMediaWhileListening) {
                    Text("Pausar la música mientras hablas")
                    Text("La música o el vídeo que suene se pausa mientras dictas y vuelve al terminar")
                }
            }

            Section {
                LabeledContent("Dictar", value: "⌥ derecho")
                KeyboardShortcuts.Recorder(for: .commandMode) {
                    Text("Modo comando")
                    Text("Transforma lo seleccionado con tu voz o escribe un dato guardado")
                }
                KeyboardShortcuts.Recorder(for: .pasteLastDictation) {
                    Text("Pegar último dictado")
                    Text("Lo pega donde esté el cursor y lo deja en el portapapeles")
                }
            } header: {
                Text("Atajos de teclado")
            } footer: {
                Text("Mantén pulsado mientras hablas o toca una vez para manos libres. ⌥ izquierdo cancela.")
            }
        }
        .formStyle(.grouped)
    }
}

private struct LanguagesSection: View {
    @Binding var languages: [String]

    var body: some View {
        Section {
            ForEach(Array(languages.enumerated()), id: \.element) { index, code in
                let name = DictationLanguage.name(for: code)
                LabeledContent {
                    RemoveRowButton(label: "Quitar \(name)") { languages.removeAll { $0 == code } }
                } label: {
                    HStack(spacing: 8) {
                        Text(index + 1, format: .number)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(name)
                    }
                }
            }
            .onMove { languages.move(fromOffsets: $0, toOffset: $1) }

            if languages.isEmpty {
                Text("Ninguno: se detecta cualquier idioma")
                    .foregroundStyle(.secondary)
            }

            let available = DictationLanguage.catalog.filter { !languages.contains($0.code) }
            if !available.isEmpty {
                Menu("Añadir idioma") {
                    ForEach(available) { language in
                        Button(language.name) { languages.append(language.code) }
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .fixedSize()
            }
        } header: {
            Text("Idiomas del dictado")
        } footer: {
            Text("Por orden de preferencia; arrastra para cambiarlo. Lo dictado sale siempre en uno de ellos, aunque suene a otro parecido.")
        }
    }
}

/// Settings › Diccionario: spellings Susurro must get right.
struct DictionarySettings: View {
    @Binding var terms: [String]
    @State private var newTerm = ""

    var body: some View {
        Form {
            Section {
                ForEach(terms, id: \.self) { term in
                    LabeledContent {
                        RemoveRowButton(label: "Quitar \(term)") { terms.removeAll { $0 == term } }
                    } label: {
                        Text(term)
                    }
                }
                .onMove { terms.move(fromOffsets: $0, toOffset: $1) }

                if terms.isEmpty {
                    Text("Aún no hay términos")
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    TextField("Nuevo término", text: $newTerm, prompt: Text("p. ej. Kubernetes"))
                        .onSubmit(add)
                    Button("Añadir", action: add)
                        .disabled(trimmedNewTerm.isEmpty)
                }
            } footer: {
                Text("Nombres propios, marcas y jerga que Susurro debe escribir siempre así. Si la lista es larga, los primeros cuentan más.")
            }
        }
        .formStyle(.grouped)
    }

    private var trimmedNewTerm: String {
        newTerm.trimmingCharacters(in: .whitespaces)
    }

    private func add() {
        let term = trimmedNewTerm
        guard !term.isEmpty else { return }
        newTerm = ""
        if !terms.contains(term) { terms.append(term) }
    }
}

/// Settings › Modelos: the services Susurro calls, their keys and the models it asks for.
struct ModelsSettings: View {
    @Binding var form: SettingsForm
    /// What is in effect, to say when a change is waiting for a key.
    let saved: Config

    var body: some View {
        let applied = form.applied(to: saved)
        Form {
            Section {
                SecureField("Groq", text: $form.groqApiKey, prompt: Text("gsk_…"))
                if form.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    SettingsWarning("Falta la API key de Groq",
                                    detail: applied.hasKey ? "Mientras tanto se usa la anterior" : "Sin ella no se puede dictar")
                }
                SecureField("OpenRouter", text: $form.openRouterApiKey, prompt: Text("Opcional"))
            } header: {
                Text("API keys")
            } footer: {
                Text("Groq transcribe tu voz y refina el texto; consíguela gratis en [console.groq.com](https://console.groq.com/keys). OpenRouter da acceso a otros modelos; consíguela en [openrouter.ai](https://openrouter.ai/keys).")
            }

            Section {
                TextField("Modelo", text: $form.transcriptionModel, prompt: Text(Config.defaultTranscriptionModel))
            } header: {
                Text("Transcripción")
            } footer: {
                Text("Whisper en Groq convierte tu voz en texto.")
            }

            Section {
                LabeledContent("Perfil") {
                    PopUpPicker(title: "Perfil", selection: $form.cleanupPreset, options: [
                        .item(CleanupPreset.qwenGroq.title, .qwenGroq),
                        .item(CleanupPreset.geminiOpenRouter.title, .geminiOpenRouter),
                        .separator,
                        .item(CleanupPreset.custom.title, .custom),
                    ])
                }
                if form.cleanupPreset == .custom {
                    ProviderPicker(provider: $form.cleanupProvider)
                    TextField("Modelo", text: $form.cleanupModel, prompt: Text(form.cleanupProvider.defaultCleanupModel))
                    LabeledContent("Razonamiento") {
                        PopUpPicker(title: "Razonamiento", selection: $form.cleanupReasoningEffort, options: [
                            .item("Por defecto del modelo", nil),
                            .item("Mínimo", .minimal),
                            .item("Bajo", .low),
                            .item("Medio", .medium),
                            .item("Alto", .high),
                        ])
                    }
                }
                if form.cleanupProvider == .openRouter, !applied.hasOpenRouterKey {
                    MissingOpenRouterKey(inUse: applied.cleanupProvider)
                }
            } header: {
                Text("Refinado del dictado")
            } footer: {
                Text(cleanupFooter)
            }

            Section {
                ProviderPicker(provider: $form.commandProvider)
                TextField("Modelo", text: $form.commandModel, prompt: Text(form.commandProvider.defaultCommandModel))
                if form.commandProvider == .openRouter, !applied.hasOpenRouterKey {
                    MissingOpenRouterKey(inUse: applied.commandProvider)
                }
                TextField("Límite de selección", value: $form.maxCommandSelection, format: .number,
                          prompt: Text("Sin límite"))
            } header: {
                Text("Modo comando")
            } footer: {
                Text("El límite, en caracteres, evita mandar al modelo selecciones enormes.")
            }
        }
        .formStyle(.grouped)
    }

    private var cleanupFooter: String {
        switch form.cleanupPreset {
        case .qwenGroq:
            "Limpia y puntúa lo que dictas. Qwen 3.8 en Groq responde en ~0,3 s."
        case .geminiOpenRouter:
            "Limpia y puntúa lo que dictas. Gemini 3.8 Flash en OpenRouter (razonamiento mínimo) es más preciso en autocorrecciones (~1,6 s)."
        case .custom:
            "Limpia y puntúa lo que dictas."
        }
    }
}

private struct ProviderPicker: View {
    @Binding var provider: LLMProvider

    var body: some View {
        LabeledContent("Proveedor") {
            PopUpPicker(title: "Proveedor", selection: $provider, options: LLMProvider.allCases.map {
                .item($0.displayName, $0)
            })
        }
    }
}

/// Native AppKit pop-up button for grouped Settings forms. SwiftUI's `Picker` loses its
/// menu hit targets on macOS 26/27 after switching panes or conditionally inserting rows
/// inside `.formStyle(.grouped)`; a borderless `NSPopUpButton` looks identical and always
/// opens its menu.
struct PopUpPicker<Selection: Hashable>: NSViewRepresentable {
    enum Option: Equatable {
        case item(String, Selection)
        case separator
    }

    let title: String
    @Binding var selection: Selection
    let options: [Option]

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = ActivatingPopUpButton(frame: .zero, pullsDown: false)
        button.isBordered = false
        button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        button.setAccessibilityLabel(title)
        button.target = context.coordinator
        button.action = #selector(Coordinator.changed(_:))
        sync(button, coordinator: context.coordinator)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = $selection
        button.setAccessibilityLabel(title)
        sync(button, coordinator: context.coordinator)
    }

    private func sync(_ button: NSPopUpButton, coordinator: Coordinator) {
        if coordinator.options != options {
            button.removeAllItems()
            for option in options {
                switch option {
                case .item(let title, _):
                    button.addItem(withTitle: title)
                case .separator:
                    button.menu?.addItem(.separator())
                }
            }
            coordinator.options = options
        }
        if let index = options.firstIndex(where: {
            if case .item(_, let value) = $0 { return value == selection }
            return false
        }), button.indexOfSelectedItem != index {
            button.selectItem(at: index)
        }
    }

    final class Coordinator: NSObject {
        var selection: Binding<Selection>
        var options: [Option] = []

        init(selection: Binding<Selection>) {
            self.selection = selection
        }

        @objc func changed(_ sender: NSPopUpButton) {
            let index = sender.indexOfSelectedItem
            guard options.indices.contains(index),
                  case .item(_, let value) = options[index]
            else { return }
            selection.wrappedValue = value
        }
    }
}

/// Ensures the app and window are active before opening the pop-up menu, so clicks while
/// another app holds focus never drop the menu tracking loop.
private final class ActivatingPopUpButton: NSPopUpButton {
    override func mouseDown(with event: NSEvent) {
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
        if let window, !window.isKeyWindow {
            window.makeKeyAndOrderFront(nil)
        }
        super.mouseDown(with: event)
    }
}

private struct MissingOpenRouterKey: View {
    let inUse: LLMProvider

    var body: some View {
        SettingsWarning("Falta la API key de OpenRouter",
                        detail: inUse == .openRouter ? nil : "Mientras tanto se usa \(inUse.displayName)")
    }
}

/// A form row that says what is missing and what happens meanwhile.
struct SettingsWarning: View {
    let title: String
    let detail: String?

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        Label {
            Text(title)
            if let detail { Text(detail) }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
        }
    }
}

/// The trailing (−) that removes a row from a settings list.
struct RemoveRowButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(label)
        .accessibilityLabel(label)
    }
}
