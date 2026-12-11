import Foundation

/// Keys that are not plain characters. Raw values are the canonical config spelling.
public enum NamedKey: String, CaseIterable, Sendable {
    case enter = "Enter", tab = "Tab", space = "Space", backspace = "Backspace"
    /// Forward delete (⌦). The big "delete" key on a Mac keyboard is `backspace`.
    case delete = "Delete"
    case escape = "Escape"
    /// PC keyboards' Insert, which macOS reports as the Help key.
    case insert = "Insert"
    case home = "Home", end = "End", pageUp = "PageUp", pageDown = "PageDown"
    case up = "Up", down = "Down", left = "Left", right = "Right"
    case f1 = "F1", f2 = "F2", f3 = "F3", f4 = "F4", f5 = "F5", f6 = "F6", f7 = "F7", f8 = "F8", f9 = "F9", f10 = "F10"
    case f11 = "F11", f12 = "F12", f13 = "F13", f14 = "F14", f15 = "F15", f16 = "F16", f17 = "F17", f18 = "F18", f19 = "F19", f20 = "F20"

    public var isFunctionKey: Bool { rawValue.count >= 2 && rawValue.hasPrefix("F") && rawValue.dropFirst().allSatisfy(\.isNumber) }
    public var isNavigation: Bool { [.home, .end, .pageUp, .pageDown, .up, .down, .left, .right].contains(self) }

    static let aliases: [String: NamedKey] = [
        "return": .enter, "esc": .escape, "del": .delete, "forwarddelete": .delete,
        "help": .insert, "ins": .insert, "pgup": .pageUp, "pgdn": .pageDown, "pagedn": .pageDown,
        "arrowup": .up, "arrowdown": .down, "arrowleft": .left, "arrowright": .right,
        "back": .backspace,
    ]

    static func parse(_ text: String) -> NamedKey? {
        let lowered = text.lowercased()
        return allCases.first { $0.rawValue.lowercased() == lowered } ?? aliases[lowered]
    }
}

public enum Key: Hashable, Sendable {
    /// A printable key, lowercased, as typed without modifiers on the current layout.
    case character(Character)
    case named(NamedKey)
}

public struct KeyModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let control = KeyModifiers(rawValue: 1 << 0)
    public static let option = KeyModifiers(rawValue: 1 << 1)
    public static let shift = KeyModifiers(rawValue: 1 << 2)
    public static let command = KeyModifiers(rawValue: 1 << 3)

    /// Display order follows the macOS convention ⌃⌥⇧⌘.
    static let ordered: [(KeyModifiers, String)] = [(.control, "Ctrl"), (.option, "Opt"), (.shift, "Shift"), (.command, "Cmd")]

    static let names: [String: KeyModifiers] = [
        "cmd": .command, "command": .command, "meta": .command, "super": .command,
        "ctrl": .control, "control": .control,
        "opt": .option, "option": .option, "alt": .option,
        "shift": .shift,
    ]
}

/// One key plus modifiers, e.g. `Cmd+Shift+B`. Shifted symbols are written as their base key
/// with Shift (`Cmd+Shift+.`, not `Cmd+>`), because that is how key events are matched.
public struct KeyChord: Hashable, Sendable, CustomStringConvertible {
    public let modifiers: KeyModifiers
    public let key: Key

    public init(_ key: Key, _ modifiers: KeyModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    public init(_ named: NamedKey, _ modifiers: KeyModifiers = []) {
        self.init(.named(named), modifiers)
    }

    public init(_ character: Character, _ modifiers: KeyModifiers = []) {
        self.init(.character(Character(character.lowercased())), modifiers)
    }

    public struct ParseError: Error, Equatable, CustomStringConvertible {
        public let text: String
        public let reason: String
        public var description: String { "cannot parse key \"\(text)\": \(reason)" }
    }

    /// Parses `Cmd+Shift+B`, `F5`, `Ctrl+Tab`, `Opt+F7`, `Cmd++` (plus key). Case-insensitive.
    public static func parse(_ text: String) throws -> KeyChord {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { throw ParseError(text: text, reason: "empty") }

        var parts = trimmed.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        // "Cmd++" splits into ["Cmd", "", ""]: the key itself is "+".
        if trimmed.hasSuffix("++") || trimmed == "+" {
            parts = Array(parts.dropLast(2)) + ["+"]
        }
        guard let keyText = parts.last?.trimmingCharacters(in: .whitespaces), !keyText.isEmpty else {
            throw ParseError(text: text, reason: "missing key")
        }

        var modifiers: KeyModifiers = []
        for part in parts.dropLast() {
            guard let modifier = KeyModifiers.names[part.trimmingCharacters(in: .whitespaces).lowercased()] else {
                throw ParseError(text: text, reason: "unknown modifier \"\(part)\"")
            }
            modifiers.insert(modifier)
        }

        if let named = NamedKey.parse(keyText) {
            return KeyChord(.named(named), modifiers)
        }
        if keyText.lowercased() == "plus" { return KeyChord(Character("+"), modifiers) }
        guard keyText.count == 1, let character = keyText.first else {
            throw ParseError(text: text, reason: "unknown key \"\(keyText)\"")
        }
        return KeyChord(character, modifiers)
    }

    /// Canonical config spelling: `Ctrl+Opt+Shift+Cmd+X`.
    public var description: String {
        let keyText: String = switch key {
        case .named(let named): named.rawValue
        case .character(let character): character.isLetter ? character.uppercased() : String(character)
        }
        return (KeyModifiers.ordered.filter { modifiers.contains($0.0) }.map(\.1) + [keyText]).joined(separator: "+")
    }

    /// Whether a focused text field must keep this chord for ordinary editing: typing, caret
    /// movement and the standard Cmd editing shortcuts. Function keys and other Cmd/Ctrl chords
    /// still reach commands while editing.
    public var isReservedForTextEditing: Bool {
        let hasCommandOrControl = modifiers.contains(.command) || modifiers.contains(.control)
        switch key {
        case .named(let named):
            if named.isFunctionKey { return false }
            if named == .tab { return !hasCommandOrControl }
            if named.isNavigation || named == .backspace || named == .delete {
                // Cmd/Opt/Ctrl + arrows move by word/line; still text editing.
                return true
            }
            return !hasCommandOrControl
        case .character(let character):
            if !hasCommandOrControl { return true }
            if modifiers.contains(.command) { return "acvxz".contains(character) }
            // Emacs-style Ctrl bindings in text fields (Ctrl+A/E/K/...).
            return modifiers == [.control] && "abdefhknpt".contains(character)
        }
    }
}
