import AppKit

enum WritingShortcut {
    static func requestsCompletion(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        keyCode == 49 && modifiers.intersection([.command, .control, .option, .shift]) == [.control, .shift]
    }

    /// Control–Option–S. Return, including keypad Enter, is never a writing command.
    static func checksParagraph(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
        keyCode == 1 && modifiers.intersection([.command, .control, .option, .shift]) == [.control, .option]
    }
}

enum WritingInputPolicy {
    /// Web editors can expose the placeholder or an invisible formatting
    /// character as AXValue while the field still looks empty.
    static func hasDraft(_ value: String, placeholder: String?) -> Bool {
        guard value.unicodeScalars.contains(where: {
            !$0.properties.isWhitespace && $0.properties.generalCategory != .format
        }) else { return false }
        guard let placeholder, !placeholder.isEmpty else { return true }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
            != placeholder.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Use control metadata, never the user's draft, to distinguish prose from navigation.
    static func allowsSuggestions(role: String, subrole: String?, labels: [String]) -> Bool {
        guard ["AXTextField", "AXTextArea", "AXComboBox"].contains(role),
              subrole != "AXSecureTextField", subrole != "AXSearchField" else { return false }
        let navigationLabels = ["search", "find", "filter", "address", "url", "website", "hostname",
                                "host name", "ip address", "command", "jump to", "quick connect"]
        return !labels.contains { label in
            let label = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return navigationLabels.contains { term in
                label == term || label.hasPrefix(term + " ") || label.hasPrefix(term + "…")
                    || label.hasPrefix(term + "...") || label.hasPrefix(term + ":")
            }
        }
    }
}
