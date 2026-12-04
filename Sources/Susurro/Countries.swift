import Foundation

/// Countries by their Spanish name, for the type-ahead country fields in Settings. Values
/// are stored as ISO codes when the name is a known country, and as typed otherwise
/// («Española» stays «Española»).
enum Countries {
    private static let spanish = Locale(identifier: "es")

    private static let all: [(code: String, name: String, folded: String)] = Locale.Region.isoRegions
        .map(\.identifier)
        .filter { $0.count == 2 && $0.allSatisfy(\.isLetter) }
        .compactMap { code in spanish.localizedString(forRegionCode: code).map { (code, $0, fold($0)) } }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

    static func code(forTyped text: String) -> String {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let folded = fold(typed)
        return all.first { $0.folded == folded }?.code ?? typed
    }

    static func name(for code: String) -> String {
        all.first { $0.code == code.uppercased() }?.name ?? code
    }

    /// Names that start with the typed text first, then names that contain it.
    static func suggestions(for text: String, limit: Int) -> [String] {
        let typed = fold(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !typed.isEmpty, !all.contains(where: { $0.folded == typed }) else { return [] }
        let starting = all.filter { $0.folded.hasPrefix(typed) }
        let containing = all.filter { !$0.folded.hasPrefix(typed) && $0.folded.contains(typed) }
        return (starting + containing).prefix(limit).map(\.name)
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: spanish)
    }
}
