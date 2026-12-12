import AppKit
import CatCore

/// One link of the command chain: window → active panel → active tab. A handler answers for
/// the commands it owns and delegates the rest to the next link.
@MainActor
protocol CommandHandler: AnyObject {
    func canPerform(_ command: Command) -> Bool
    /// Performs `command` if possible; returns whether anything handled it.
    @discardableResult func perform(_ command: Command) -> Bool
    /// Checkmark state for toggle commands in menus.
    func isChecked(_ command: Command) -> Bool
}

extension CommandHandler {
    func isChecked(_ command: Command) -> Bool { false }
}

/// Target of every command menu item and toolbar button; the app-level handler gets the first
/// look, then the main window's chain.
@MainActor
final class CommandRouter: NSObject, NSMenuItemValidation, NSToolbarItemValidation {
    weak var appHandler: CommandHandler?
    weak var windowHandler: CommandHandler?

    /// The key that triggered the command being performed (nil for menus and toolbar). Lets a
    /// handler give one command a key-specific meaning, e.g. Right expands tree rows where
    /// Enter opens. Set here rather than read from `NSApp.currentEvent`, because commands from
    /// the system event tap run after their key event is gone.
    private(set) var triggeringChord: KeyChord?

    func canPerform(_ command: Command) -> Bool {
        (appHandler?.canPerform(command) ?? false) || (windowHandler?.canPerform(command) ?? false)
    }

    @discardableResult
    func perform(_ command: Command, chord: KeyChord? = nil) -> Bool {
        triggeringChord = chord
        defer {
            triggeringChord = nil
            if chord != nil { scheduleToolbarValidation() }
        }
        if appHandler?.canPerform(command) == true { return appHandler?.perform(command) ?? false }
        if windowHandler?.canPerform(command) == true { return windowHandler?.perform(command) ?? false }
        return false
    }

    /// AppKit re-validates toolbar items after the events it handles itself; a bound key is
    /// consumed before that (`CatApplication.sendEvent`, the event tap), so toggle icons such as
    /// list/tree and hidden files would keep showing the old state. Next turn of the run loop,
    /// after the command's state change.
    private func scheduleToolbarValidation() {
        DispatchQueue.main.async {
            for window in NSApp.windows { window.toolbar?.validateVisibleItems() }
        }
    }

    @objc func performCommand(_ sender: Any?) {
        guard let command = Self.command(from: sender) else { return }
        Log.shortcuts.debug("Command \(command.rawValue, privacy: .public) from menu/toolbar")
        perform(command)
    }

    func isChecked(_ command: Command) -> Bool {
        (appHandler?.isChecked(command) ?? false) || (windowHandler?.isChecked(command) ?? false)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let command = Self.command(from: menuItem) else { return false }
        menuItem.state = isChecked(command) ? .on : .off
        return canPerform(command)
    }

    /// Toolbar items are validated after every event, which keeps toggle icons current too
    /// (switching panels or tabs changes which state they show).
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard let command = Command(rawValue: item.itemIdentifier.rawValue) else { return false }
        let symbol = MainWindowController.symbol(for: command, checked: isChecked(command))
        if toolbarSymbols[item.itemIdentifier] != symbol {
            toolbarSymbols[item.itemIdentifier] = symbol
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: command.title)
        }
        return canPerform(command)
    }

    /// The symbol each toolbar item shows, so validation only swaps images that changed.
    private var toolbarSymbols: [NSToolbarItem.Identifier: String] = [:]

    static func command(from sender: Any?) -> Command? {
        if let item = sender as? NSMenuItem, let raw = item.representedObject as? String { return Command(rawValue: raw) }
        if let item = sender as? NSToolbarItem { return Command(rawValue: item.itemIdentifier.rawValue) }
        return nil
    }
}

/// The single path for bound keys. Fed by `CatApplication.sendEvent` (level 1) and the
/// system event tap (level 2).
@MainActor
final class KeyDispatcher {
    var keymap: Keymap
    let router: CommandRouter
    weak var mainWindow: NSWindow?

    init(keymap: Keymap, router: CommandRouter) {
        self.keymap = keymap
        self.router = router
    }

    /// Whether `chord` would be consumed as a command right now (so the event tap may swallow it).
    func command(forKeyDownIn window: NSWindow?, chord: KeyChord) -> Command? {
        // Only the main window's own key events: dialogs, popovers and sheets keep their keys.
        guard let mainWindow, let window, window === mainWindow, mainWindow.isKeyWindow,
              mainWindow.attachedSheet == nil else { return nil }
        guard let command = keymap.command(for: chord) else { return nil }
        if chord.isReservedForTextEditing && Self.isEditingText(in: mainWindow) { return nil }
        return command
    }

    /// Handles a key-down event; returns true when it was consumed as a command. A bound key is
    /// consumed even when its command is unavailable right now, so it never falls through to
    /// AppKit's default meaning (Tab focus loop, Ctrl+Tab window tabs, ...).
    func handle(_ event: NSEvent) -> Bool {
        guard let chord = KeyEventTranslator.chord(for: event) else { return false }
        guard let command = command(forKeyDownIn: event.window, chord: chord) else {
            return editText(event, chord: chord)
        }
        Log.shortcuts.debug("Key \(chord.description, privacy: .public) → \(command.rawValue, privacy: .public)")
        router.perform(command, chord: chord)
        return true
    }

    /// A bound key that belongs to the text field being edited in the main window (rename, path
    /// bar, filter box): Left, Enter, Esc, Cmd+Left, Cmd+C, … Handed to the field directly,
    /// because on the normal route AppKit tries the menu bar's shortcuts first, and Left would
    /// run Enclosing Folder from the Go menu. Cmd+C/X/V/A/Z become their editing actions: the
    /// Edit menu items that would normally send them don't carry those keys while commands use
    /// them. Returns true when the key was delivered.
    private func editText(_ event: NSEvent, chord: KeyChord) -> Bool {
        guard let window = event.window, window === mainWindow, window.attachedSheet == nil,
              Self.isEditingText(in: window), keymap.command(for: chord) != nil else { return false }
        if let action = Self.editingAction(for: chord) {
            NSApp.sendAction(action, to: nil, from: nil)
        } else {
            window.sendEvent(event)
        }
        return true
    }

    /// Keys typed in any other window (the Find sheet, an alert, a prompt) belong to that window.
    /// A bound key would still reach its command through the menu bar's shortcut there (AppKit
    /// matches menu shortcuts for sheets without asking `CommandMenu`), so Left would go to the
    /// parent folder and Cmd+C copy files. Such a key skips the menu bar: the window's own
    /// controls get it (buttons' Return/Esc), then its focused view. Returns true when delivered.
    func deliverToOtherWindow(_ event: NSEvent) -> Bool {
        guard let window = event.window, window !== mainWindow,
              let chord = KeyEventTranslator.chord(for: event), keymap.command(for: chord) != nil else { return false }
        if window.performKeyEquivalent(with: event) { return true }
        // Text editing shortcuts normally arrive through the Edit menu.
        if let action = Self.editingAction(for: chord) {
            NSApp.sendAction(action, to: nil, from: nil)
            return true
        }
        window.sendEvent(event)
        return true
    }

    private static func editingAction(for chord: KeyChord) -> Selector? {
        guard case .character(let character) = chord.key else { return nil }
        switch (chord.modifiers, character.lowercased()) {
        case ([.command], "a"): return #selector(NSText.selectAll(_:))
        case ([.command], "c"): return #selector(NSText.copy(_:))
        case ([.command], "x"): return #selector(NSText.cut(_:))
        case ([.command], "v"): return #selector(NSText.paste(_:))
        case ([.command], "z"): return Selector(("undo:"))
        case ([.command, .shift], "z"): return Selector(("redo:"))
        default: return nil
        }
    }

    static func isEditingText(in window: NSWindow) -> Bool {
        guard let textView = window.firstResponder as? NSTextView else { return false }
        return textView.isEditable
    }
}
