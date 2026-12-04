import SwiftUI

/// Settings › Mis datos: what Command Mode can type for the user when nothing is selected.
struct MyDataSettings: View {
    @Binding var draft: VaultDraft
    let saveFailed: Bool
    @State private var expandedAddresses: Set<UUID> = []

    var body: some View {
        Form {
            Section {
            } footer: {
                Text("El modo comando los escribe donde esté el cursor cuando no hay nada seleccionado. Prueba con «pon mi email del trabajo».")
            }

            if saveFailed { KeychainSaveFailed() }

            Section("Persona") {
                TextField("Nombre", text: $draft.givenName)
                TextField("Primer apellido", text: $draft.firstSurname)
                TextField("Segundo apellido", text: $draft.secondSurname)
                BirthDateRow(date: $draft.birthDate)
                CountryPicker(title: "Nacionalidad", code: $draft.nationality)
                TextField("DNI/NIE", text: $draft.idDocument)
            }

            LabeledRowsSection(title: "Emails", addTitle: "Añadir email", rows: $draft.emails,
                               labelPrompt: "Trabajo", valuePrompt: "tu@correo.com", ranked: true)
            LabeledRowsSection(title: "Teléfonos", addTitle: "Añadir teléfono", rows: $draft.phones,
                               labelPrompt: "Móvil", valuePrompt: "+34 600 000 000", ranked: true)
            addresses
            LabeledRowsSection(title: "Otros datos", addTitle: "Añadir dato", rows: $draft.extras,
                               labelPrompt: "Matrícula", valuePrompt: "Valor", ranked: false)

            Section {
            } footer: {
                Text("Se guardan en el Llavero de este Mac. El modelo solo ve sus nombres, como «Email · Trabajo», nunca los valores.")
            }
        }
        .formStyle(.grouped)
    }

    private var addresses: some View {
        Section {
            ForEach($draft.addresses) { $row in
                DisclosureGroup(isExpanded: expansion(of: row.id)) {
                    TextField("Nombre", text: $row.address.name, prompt: Text("Mi casa"))
                    TextField("Calle", text: $row.address.street)
                    TextField("Número", text: $row.address.number)
                    TextField("Piso, puerta", text: $row.address.extra)
                    TextField("Código postal", text: $row.address.postalCode)
                    TextField("Ciudad", text: $row.address.city)
                    TextField("Provincia", text: $row.address.province)
                    CountryPicker(title: "País", code: $row.address.country)
                    RemoveItemButton(title: "Quitar dirección") {
                        draft.addresses.removeAll { $0.id == row.id }
                    }
                } label: {
                    AddressSummary(address: row.address)
                }
            }
            .onMove { draft.addresses.move(fromOffsets: $0, toOffset: $1) }

            Button("Añadir dirección") {
                let row = VaultDraft.AddressRow(address: Address(name: ""))
                draft.addresses.append(row)
                expandedAddresses.insert(row.id)
            }
        } header: {
            Text("Direcciones")
        } footer: {
            Text("La primera es la principal. Ponles el nombre con el que las pedirás: «Mi casa», «Casa de mi madre».")
        }
    }

    private func expansion(of id: UUID) -> Binding<Bool> {
        Binding {
            expandedAddresses.contains(id)
        } set: { expanded in
            if expanded { expandedAddresses.insert(id) } else { expandedAddresses.remove(id) }
        }
    }
}

/// Settings › Fragmentos: texts Command Mode pastes by name («pon mi firma»).
struct SnippetsSettings: View {
    @Binding var snippets: [VaultDraft.SnippetRow]
    let saveFailed: Bool
    @State private var expanded: Set<UUID> = []

    var body: some View {
        if snippets.isEmpty {
            ContentUnavailableView {
                Label("Aún no hay fragmentos", systemImage: "text.quote")
            } description: {
                Text("Guarda tu firma, el enlace a tu calendario o una respuesta tipo, y pégalos diciendo su nombre con el modo comando.")
            } actions: {
                Button("Añadir fragmento", action: add)
            }
            .frame(height: 320)
        } else {
            Form {
                if saveFailed { KeychainSaveFailed() }

                Section {
                    ForEach($snippets) { $row in
                        DisclosureGroup(isExpanded: expansion(of: row.id)) {
                            TextField("Nombre", text: $row.snippet.name, prompt: Text("Firma"))
                            SnippetTextEditor(text: $row.snippet.text)
                            RemoveItemButton(title: "Quitar fragmento") {
                                snippets.removeAll { $0.id == row.id }
                            }
                        } label: {
                            SnippetSummary(snippet: row.snippet)
                        }
                    }
                    .onMove { snippets.move(fromOffsets: $0, toOffset: $1) }

                    Button("Añadir fragmento", action: add)
                } footer: {
                    Text("Sin nada seleccionado, mantén el atajo del modo comando y di su nombre, por ejemplo «pon mi firma».")
                }
            }
            .formStyle(.grouped)
        }
    }

    private func add() {
        let row = VaultDraft.SnippetRow(snippet: Snippet(name: "", text: ""))
        snippets.append(row)
        expanded.insert(row.id)
    }

    private func expansion(of id: UUID) -> Binding<Bool> {
        Binding {
            expanded.contains(id)
        } set: { isExpanded in
            if isExpanded { expanded.insert(id) } else { expanded.remove(id) }
        }
    }
}

/// Shown instead of Mis datos and Fragmentos when the Keychain could not be read, so that
/// nothing ever overwrites the user's data with an empty form.
struct UnreadableVaultView: View {
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No se pudo leer el Llavero", systemImage: "lock.trianglebadge.exclamationmark")
        } description: {
            Text("Si macOS te pregunta, permite que Susurro use su elemento «Susurro · Mis datos».")
        } actions: {
            Button("Volver a intentarlo", action: retry)
        }
        .frame(height: 320)
    }
}

private struct KeychainSaveFailed: View {
    var body: some View {
        Section {
            SettingsWarning("No se pudo guardar en el Llavero",
                            detail: "Se vuelve a intentar con el próximo cambio y al cerrar la ventana")
        }
    }
}

private struct LabeledRowsSection: View {
    let title: String
    let addTitle: String
    @Binding var rows: [VaultDraft.Row]
    let labelPrompt: String
    let valuePrompt: String
    let ranked: Bool

    var body: some View {
        Section {
            ForEach($rows) { $row in
                HStack(spacing: 8) {
                    TextField("Etiqueta", text: $row.label, prompt: Text(labelPrompt))
                        .frame(width: 140)
                    TextField("Valor", text: $row.value, prompt: Text(valuePrompt))
                    RemoveRowButton(label: "Quitar \(row.label.isEmpty ? title.lowercased() : row.label)") {
                        rows.removeAll { $0.id == row.id }
                    }
                }
                .labelsHidden()
            }
            .onMove { rows.move(fromOffsets: $0, toOffset: $1) }

            Button(addTitle) { rows.append(VaultDraft.Row()) }
        } header: {
            Text(title)
        } footer: {
            if ranked {
                Text("El primero es el principal: se usa si no dices cuál.")
            }
        }
    }
}

/// Removing a whole address or snippet takes opening it first, so a stray click on a
/// collapsed row never deletes it.
private struct RemoveItemButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        HStack {
            Spacer()
            Button(title, role: .destructive, action: action)
        }
    }
}

/// A multi-line field drawn like a text view, since a snippet is usually several lines.
private struct SnippetTextEditor: View {
    @Binding var text: String

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .scrollContentBackground(.hidden)
            .padding(4)
            .frame(minHeight: 88)
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            .accessibilityLabel("Texto")
    }
}

private struct AddressSummary: View {
    let address: Address

    var body: some View {
        let summary = DataCatalog.lines(of: address, in: Locale(identifier: "es")).joined(separator: ", ")
        VStack(alignment: .leading, spacing: 2) {
            Text(address.name.isEmpty ? "Dirección sin nombre" : address.name)
                .foregroundStyle(address.name.isEmpty ? .secondary : .primary)
            if !summary.isEmpty {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct SnippetSummary: View {
    let snippet: Snippet

    var body: some View {
        let firstLine = snippet.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        VStack(alignment: .leading, spacing: 2) {
            Text(snippet.name.isEmpty ? "Fragmento sin nombre" : snippet.name)
                .foregroundStyle(snippet.name.isEmpty ? .secondary : .primary)
            if !firstLine.isEmpty {
                Text(firstLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct BirthDateRow: View {
    @Binding var date: Date?

    var body: some View {
        LabeledContent("Fecha de nacimiento") {
            if let picked = Binding($date) {
                HStack(spacing: 8) {
                    DatePicker("Fecha de nacimiento", selection: picked, displayedComponents: .date)
                        .labelsHidden()
                        .datePickerStyle(.field)
                    RemoveRowButton(label: "Quitar la fecha de nacimiento") { date = nil }
                }
            } else {
                Button("Añadir") {
                    date = Calendar.current.date(from: DateComponents(year: 1990, month: 1, day: 1))
                }
            }
        }
    }
}

/// Typed with suggestions rather than picked from a 250-country menu, which runs off the
/// screen. Stored as the ISO code when the name is a known country.
private struct CountryPicker: View {
    let title: String
    @Binding var code: String
    /// What the user typed, kept apart from the stored code so the field never rewrites
    /// itself mid-typing («es» is also Spain's code).
    @State private var text: String

    init(title: String, code: Binding<String>) {
        self.title = title
        _code = code
        _text = State(initialValue: Countries.name(for: code.wrappedValue))
    }

    var body: some View {
        TextField(title, text: $text, prompt: Text("Escribe un país"))
            .textInputSuggestions {
                ForEach(Countries.suggestions(for: text, limit: 8), id: \.self) { country in
                    Text(country).textInputCompletion(country)
                }
            }
            .onChange(of: text) { _, typed in
                code = Countries.code(forTyped: typed)
            }
    }
}
