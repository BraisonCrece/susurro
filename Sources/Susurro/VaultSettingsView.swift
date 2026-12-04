import SwiftUI

/// Settings › Mis datos: what Command Mode can type for the user when nothing is selected.
struct MyDataSettings: View {
    @Binding var draft: VaultDraft
    @State private var expandedAddresses: Set<UUID> = []

    var body: some View {
        Form {
            Section {
                TextField("Nombre", text: $draft.givenName)
                TextField("Primer apellido", text: $draft.firstSurname)
                TextField("Segundo apellido", text: $draft.secondSurname)
                BirthDateRow(date: $draft.birthDate)
                CountryPicker(title: "Nacionalidad", code: $draft.nationality)
                TextField("DNI/NIE", text: $draft.idDocument)
            } header: {
                Text("Persona")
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
                Text("Sin seleccionar nada, mantén el atajo del modo comando y di, por ejemplo, «pon mi email del trabajo». Se guarda en el Llavero de este Mac: el modelo solo ve los nombres («Email · Trabajo»), nunca los valores.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                    Button("Quitar esta dirección", role: .destructive) {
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
            Text("Ponles el nombre con el que las vas a pedir: «Mi casa», «Casa de mi madre», «Residencia fiscal». La primera es la principal; arrastra para reordenar.")
                .font(.caption)
                .foregroundStyle(.secondary)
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
    @State private var selection: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Textos que pegas a menudo: tu firma, el enlace a tu calendario, una respuesta tipo. Sin seleccionar nada, mantén el atajo del modo comando y di su nombre, por ejemplo «pon mi firma».")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 6) {
                    List(selection: $selection) {
                        ForEach(snippets) { row in
                            Text(row.snippet.name.isEmpty ? "Sin nombre" : row.snippet.name)
                                .foregroundStyle(row.snippet.name.isEmpty ? .secondary : .primary)
                                .tag(row.id)
                        }
                        .onMove { snippets.move(fromOffsets: $0, toOffset: $1) }
                    }
                    .listStyle(.bordered)

                    HStack(spacing: 8) {
                        Button(action: add) { Image(systemName: "plus") }
                            .help("Añadir fragmento")
                        Button(action: removeSelected) { Image(systemName: "minus") }
                            .disabled(selection == nil)
                            .help("Eliminar el fragmento seleccionado")
                        Spacer()
                    }
                }
                .frame(width: 170)

                editor
            }
        }
        .padding(16)
        .onAppear {
            if selection == nil { selection = snippets.first?.id }
        }
    }

    @ViewBuilder
    private var editor: some View {
        if let index = snippets.firstIndex(where: { $0.id == selection }) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Nombre", text: $snippets[index].snippet.name, prompt: Text("Firma"))
                    .textFieldStyle(.roundedBorder)
                TextEditor(text: $snippets[index].snippet.text)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
            }
        } else if snippets.isEmpty {
            ContentUnavailableView("Aún no hay fragmentos", systemImage: "text.quote",
                                   description: Text("Añade el primero con +."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Ningún fragmento seleccionado", systemImage: "text.quote",
                                   description: Text("Elige uno de la lista."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func add() {
        let row = VaultDraft.SnippetRow(snippet: Snippet(name: "", text: ""))
        snippets.append(row)
        selection = row.id
    }

    private func removeSelected() {
        snippets.removeAll { $0.id == selection }
        selection = nil
    }
}

/// Shown instead of Mis datos and Fragmentos when the Keychain could not be read, so that
/// saving never overwrites the user's data with an empty form.
struct UnreadableVaultView: View {
    var body: some View {
        ContentUnavailableView("No se pudo leer el Llavero", systemImage: "lock.trianglebadge.exclamationmark",
                               description: Text("Cierra la configuración y vuelve a abrirla. Si macOS te pregunta, permite que Susurro use su elemento «Susurro · Mis datos»."))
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
                        .frame(width: 130)
                    TextField("Valor", text: $row.value, prompt: Text(valuePrompt))
                    Button {
                        rows.removeAll { $0.id == row.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Quitar")
                    .accessibilityLabel("Quitar \(row.label.isEmpty ? title : row.label)")
                }
                .labelsHidden()
            }
            .onMove { rows.move(fromOffsets: $0, toOffset: $1) }

            Button(addTitle) { rows.append(VaultDraft.Row()) }
        } header: {
            Text(title)
        } footer: {
            if ranked {
                Text("El primero es el principal: se usa si no dices cuál. Arrastra para reordenar.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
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

private struct BirthDateRow: View {
    @Binding var date: Date?

    var body: some View {
        LabeledContent("Fecha de nacimiento") {
            if let picked = Binding($date) {
                HStack(spacing: 8) {
                    DatePicker("Fecha de nacimiento", selection: picked, displayedComponents: .date)
                        .labelsHidden()
                        .datePickerStyle(.field)
                    Button {
                        date = nil
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Quitar la fecha")
                    .accessibilityLabel("Quitar la fecha de nacimiento")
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
