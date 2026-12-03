import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let pasteLastDictation = Self("pasteLastDictation", initial: .init(.v, modifiers: [.control, .shift]))
    static let commandMode = Self("commandMode", initial: .init(.space, modifiers: [.option, .shift]))
}
