import AppKit
import KeyboardShortcuts
import SwiftUI

struct SettingsView: View {
    enum Tab: Hashable { case general, dictionary, advanced }

    private let initial: Config
    private let onSave: (Config) -> Void
    private let onCancel: () -> Void

    @State private var tab: Tab
    @State private var apiKey: String
    @State private var languages: [String]
    @State private var transcriptionModel: String
    @State private var cleanupModel: String
    @State private var useCursorContext: Bool
    @State private var paragraphsInLongDictations: Bool
    @State private var dictionary: [String]
    @State private var pasteShortcut: KeyboardShortcuts.Shortcut?
    @State private var commandShortcut: KeyboardShortcuts.Shortcut?
    @State private var maxCommandSelection: String
    @State private var newTerm = ""
    @State private var selectedTerm: String?

    init(initial: Config,
         initialTab: Tab = .general,
         onSave: @escaping (Config) -> Void,
         onCancel: @escaping () -> Void) {
        self.initial = initial
        self.onSave = onSave
        self.onCancel = onCancel
        _tab = State(initialValue: initialTab)
        _apiKey = State(initialValue: initial.hasKey ? initial.groqApiKey : "")
        _languages = State(initialValue: initial.languages)
        _transcriptionModel = State(initialValue: initial.transcriptionModel)
        _cleanupModel = State(initialValue: initial.cleanupModel)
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
                Link("Conseguir una API key", destination: URL(string: "https://console.groq.com/keys")!)
                    .font(.caption)
                Spacer()
                Button("Cancelar", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Guardar", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedKey.isEmpty)
            }
            .padding(14)
        }
        .frame(width: 540, height: 560)
    }

    // MARK: - Tabs

    private var generalTab: some View {
        Form {
            Section {
                SecureField("API key de Groq", text: $apiKey)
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
                TextField("Transcripción", text: $transcriptionModel)
                TextField("Refinado", text: $cleanupModel)
            } header: {
                Text("Modelos de Groq")
            } footer: {
                Text("El modelo de transcripción convierte tu voz en texto y el de refinado lo limpia. Déjalos como están salvo que sepas lo que buscas.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section {
                TextField("Límite de selección (caracteres)", text: $maxCommandSelection, prompt: Text("Sin límite"))
            } header: {
                Text("Modo comando")
            } footer: {
                Text("Déjalo vacío para no limitar el tamaño del texto seleccionado.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Actions

    /// Pasted keys often drag a trailing newline along; whitespace in the Authorization
    /// header makes every Groq request fail.
    private var trimmedKey: String {
        apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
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
        var config = initial
        config.groqApiKey = trimmedKey
        config.languages = languages
        config.transcriptionModel = transcriptionModel
        config.cleanupModel = cleanupModel
        config.useCursorContext = useCursorContext
        config.paragraphsInLongDictations = paragraphsInLongDictations
        config.maxCommandSelectionCharacters = parsedMaxCommandSelection
        config.dictionary = dictionary
        onSave(config)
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

    func show(config: Config, onSave: @escaping (Config) -> Void) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = SettingsView(
            initial: config,
            onSave: { [weak self] updated in onSave(updated); self?.window?.close() },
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
