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
        defer { triggeringChord = nil }
        if appHandler?.canPerform(command) == true { return appHandler?.perform(command) ?? false }
        if windowHandler?.canPerform(command) == true { return windowHandler?.perform(command) ?? false }
        return false
    }

    @objc func performCommand(_ sender: Any?) {
        guard let command = Self.command(from: sender) else { return }
        Log.shortcuts.debug("Command \(command.rawValue, privacy: .public) from menu/toolbar")
        perform(command)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let command = Self.command(from: menuItem) else { return false }
        let checked = (appHandler?.isChecked(command) ?? false) || (windowHandler?.isChecked(command) ?? false)
        menuItem.state = checked ? .on : .off
        return canPerform(command)
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard let command = Command(rawValue: item.itemIdentifier.rawValue) else { return false }
        return canPerform(command)
    }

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
        guard let chord = KeyEventTranslator.chord(for: event),
              let command = command(forKeyDownIn: event.window, chord: chord) else { return false }
        Log.shortcuts.debug("Key \(chord.description, privacy: .public) → \(command.rawValue, privacy: .public)")
        router.perform(command, chord: chord)
        return true
    }

    static func isEditingText(in window: NSWindow) -> Bool {
        guard let textView = window.firstResponder as? NSTextView else { return false }
        return textView.isEditable
    }
}
