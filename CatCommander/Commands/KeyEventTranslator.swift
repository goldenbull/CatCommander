import AppKit
import Carbon.HIToolbox
import CatCore

/// NSEvent <-> KeyChord conversion: matching key presses against the keymap, and rendering
/// chords as menu key equivalents.
enum KeyEventTranslator {
    private static let namedKeyCodes: [Int: NamedKey] = [
        kVK_Return: .enter, kVK_ANSI_KeypadEnter: .enter, kVK_Tab: .tab, kVK_Space: .space,
        kVK_Delete: .backspace, kVK_ForwardDelete: .delete, kVK_Escape: .escape, kVK_Help: .insert,
        kVK_Home: .home, kVK_End: .end, kVK_PageUp: .pageUp, kVK_PageDown: .pageDown,
        kVK_UpArrow: .up, kVK_DownArrow: .down, kVK_LeftArrow: .left, kVK_RightArrow: .right,
        kVK_F1: .f1, kVK_F2: .f2, kVK_F3: .f3, kVK_F4: .f4, kVK_F5: .f5, kVK_F6: .f6, kVK_F7: .f7,
        kVK_F8: .f8, kVK_F9: .f9, kVK_F10: .f10, kVK_F11: .f11, kVK_F12: .f12, kVK_F13: .f13,
        kVK_F14: .f14, kVK_F15: .f15, kVK_F16: .f16, kVK_F17: .f17, kVK_F18: .f18, kVK_F19: .f19, kVK_F20: .f20,
    ]

    /// US-ANSI characters by key code: the fallback when the active layout produces a
    /// non-ASCII character (Cyrillic, Greek, ...), so Cmd+B keeps working on any layout -
    /// the same rule macOS menus follow.
    private static let ansiCharacters: [Int: Character] = [
        kVK_ANSI_A: "a", kVK_ANSI_B: "b", kVK_ANSI_C: "c", kVK_ANSI_D: "d", kVK_ANSI_E: "e", kVK_ANSI_F: "f",
        kVK_ANSI_G: "g", kVK_ANSI_H: "h", kVK_ANSI_I: "i", kVK_ANSI_J: "j", kVK_ANSI_K: "k", kVK_ANSI_L: "l",
        kVK_ANSI_M: "m", kVK_ANSI_N: "n", kVK_ANSI_O: "o", kVK_ANSI_P: "p", kVK_ANSI_Q: "q", kVK_ANSI_R: "r",
        kVK_ANSI_S: "s", kVK_ANSI_T: "t", kVK_ANSI_U: "u", kVK_ANSI_V: "v", kVK_ANSI_W: "w", kVK_ANSI_X: "x",
        kVK_ANSI_Y: "y", kVK_ANSI_Z: "z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Period: ".", kVK_ANSI_Comma: ",", kVK_ANSI_Slash: "/", kVK_ANSI_Semicolon: ";",
        kVK_ANSI_Quote: "'", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]", kVK_ANSI_Backslash: "\\",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_Grave: "`",
    ]

    static func chord(for event: NSEvent) -> KeyChord? {
        guard event.type == .keyDown || event.type == .keyUp else { return nil }
        let modifiers = modifiers(from: event.modifierFlags)
        let keyCode = Int(event.keyCode)
        if let named = namedKeyCodes[keyCode] {
            return KeyChord(.named(named), modifiers)
        }
        // The character this key produces with no modifiers on the current layout (so
        // Cmd+Shift+. matches "." + Shift, not ">").
        if let typed = event.characters(byApplyingModifiers: [])?.lowercased().first, typed.isASCII, !typed.isWhitespace {
            return KeyChord(.character(typed), modifiers)
        }
        if let fallback = ansiCharacters[keyCode] {
            return KeyChord(.character(fallback), modifiers)
        }
        return nil
    }

    static func modifiers(from flags: NSEvent.ModifierFlags) -> KeyModifiers {
        var result: KeyModifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.shift) { result.insert(.shift) }
        return result
    }

    /// Menu key equivalent for a chord (display only for command menus - see CommandMenu).
    static func menuKeyEquivalent(for chord: KeyChord) -> (key: String, modifiers: NSEvent.ModifierFlags) {
        var flags: NSEvent.ModifierFlags = []
        if chord.modifiers.contains(.command) { flags.insert(.command) }
        if chord.modifiers.contains(.control) { flags.insert(.control) }
        if chord.modifiers.contains(.option) { flags.insert(.option) }
        if chord.modifiers.contains(.shift) { flags.insert(.shift) }

        let key: String
        switch chord.key {
        case .character(let character):
            key = String(character)
        case .named(let named):
            key = switch named {
            case .enter: "\r"
            case .tab: "\t"
            case .space: " "
            case .backspace: "\u{8}"
            case .delete: Self.functionKey(NSDeleteFunctionKey)
            case .escape: "\u{1b}"
            case .insert: Self.functionKey(NSHelpFunctionKey)
            case .home: Self.functionKey(NSHomeFunctionKey)
            case .end: Self.functionKey(NSEndFunctionKey)
            case .pageUp: Self.functionKey(NSPageUpFunctionKey)
            case .pageDown: Self.functionKey(NSPageDownFunctionKey)
            case .up: Self.functionKey(NSUpArrowFunctionKey)
            case .down: Self.functionKey(NSDownArrowFunctionKey)
            case .left: Self.functionKey(NSLeftArrowFunctionKey)
            case .right: Self.functionKey(NSRightArrowFunctionKey)
            default: Self.functionKey(NSF1FunctionKey + (Int(named.rawValue.dropFirst()) ?? 1) - 1)
            }
        }
        return (key, flags)
    }

    private static func functionKey(_ code: Int) -> String {
        String(Character(UnicodeScalar(UInt32(code))!))
    }
}
