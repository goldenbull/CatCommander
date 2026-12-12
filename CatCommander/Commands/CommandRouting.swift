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
///
/// Command menu items show their shortcuts but never fire from the keyboard: a bound key reaches
/// its command only through `KeyDispatcher` (one path per chord - lesson 8 of the Avalonia
/// version). AppKit matches menu shortcuts in several places, some of them without asking
/// `CommandMenu` (sheets, for one), but it always validates the item first, so validation is
/// where a key press is refused. The key then goes on to the window (a text field's Left, a
/// sheet's Return) as if the menu weren't there.
@MainActor
final class CommandRouter: NSObject, NSMenuItemValidation, NSToolbarItemValidation {
    weak var appHandler: CommandHandler?
    weak var windowHandler: CommandHandler?

    /// Menus open right now (menu bar, pop-up lists, context menus). An open menu owns the
    /// keyboard: Enter picks, Esc closes, arrows move.
    private var openMenus = Set<ObjectIdentifier>()
    private var menuObservers: [NSObjectProtocol] = []

    var isTrackingMenu: Bool { !openMenus.isEmpty }

    override init() {
        super.init()
        let center = NotificationCenter.default
        menuObservers = [
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] note in
                let menu = note.object.map { ObjectIdentifier($0 as AnyObject) }
                MainActor.assumeIsolated { if let menu { self?.openMenus.insert(menu) } }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] note in
                let menu = note.object.map { ObjectIdentifier($0 as AnyObject) }
                MainActor.assumeIsolated { if let menu { self?.openMenus.remove(menu) } }
            },
            // No menu stays open once the app is in the background; never let a lost
            // notification switch shortcuts off for good.
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.openMenus.removeAll() }
            },
        ]
    }

    func canPerform(_ command: Command) -> Bool {
        (appHandler?.canPerform(command) ?? false) || (windowHandler?.canPerform(command) ?? false)
    }

    /// `chord`: the key that triggered it (nil for menus and the toolbar).
    @discardableResult
    func perform(_ command: Command, chord: KeyChord? = nil) -> Bool {
        defer { if chord != nil { scheduleToolbarValidation() } }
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
        // AppKit asking while it matches a key press against the menus (no menu is open).
        if !isTrackingMenu, NSApp.currentEvent?.type == .keyDown { return false }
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

/// Something that takes the keyboard while it shows, ahead of every command (see
/// `KeyDispatcher.keyboardOwner`).
@MainActor
protocol KeyboardOwner: AnyObject {
    /// Returns whether the key was used. An unused key that is bound to a command is dropped;
    /// any other goes on to AppKit (Cmd+Q).
    func handleKey(_ event: NSEvent) -> Bool
}

/// The single path for bound keys. Fed by `CatApplication.sendEvent` (level 1) and the
/// system event tap (level 2).
@MainActor
final class KeyDispatcher {
    private let services: AppServices
    var router: CommandRouter { services.router }
    var keymap: Keymap { services.keymap }
    weak var mainWindow: NSWindow?

    /// A popover that takes every key while it shows (Favorites, Browse Folders). It gets each
    /// key first, before commands, menu shortcuts or the window it floats over; macOS doesn't
    /// reliably make a popover the key window, so its own key handling can't be relied on.
    private(set) weak var keyboardOwner: KeyboardOwner?

    /// The dispatcher of the running app (popovers register through it).
    static var current: KeyDispatcher? { (NSApp as? CatApplication)?.keyDispatcher }

    func beginKeyboardOwnership(_ owner: KeyboardOwner) { keyboardOwner = owner }

    func endKeyboardOwnership(_ owner: KeyboardOwner) {
        if keyboardOwner === owner { keyboardOwner = nil }
    }

    /// Keys belong to an open menu or popover, not to commands.
    private var keysBelongElsewhere: Bool { router.isTrackingMenu || keyboardOwner != nil }

    init(services: AppServices) {
        self.services = services
    }

    /// Whether `chord` would be consumed as a command right now (so the event tap may swallow it).
    func command(forKeyDownIn window: NSWindow?, chord: KeyChord) -> Command? {
        // Only the main window's own key events: dialogs, popovers, sheets and menus keep their keys.
        guard !keysBelongElsewhere, let mainWindow, let window, window === mainWindow, mainWindow.isKeyWindow,
              mainWindow.attachedSheet == nil else { return nil }
        guard let command = keymap.command(for: chord) else { return nil }
        if chord.isReservedForTextEditing && Self.isEditingText(in: mainWindow) { return nil }
        return command
    }

    /// Handles a key-down event; returns true when it was consumed. A bound key is consumed even
    /// when its command is unavailable right now, so it never falls through to AppKit's default
    /// meaning (Tab focus loop, Ctrl+Tab window tabs, ...). Every other key goes on to AppKit,
    /// which delivers it to the focused view (`CommandRouter` keeps command menus out of it).
    func handle(_ event: NSEvent) -> Bool {
        if let keyboardOwner {
            if keyboardOwner.handleKey(event) { return true }
            // A bound key the popover doesn't use (Cmd+C, Cmd+W) must not act on the panel
            // behind the popover. Unbound ones (Cmd+Q) go on.
            guard let chord = KeyEventTranslator.chord(for: event) else { return false }
            return keymap.command(for: chord) != nil
        }
        guard let chord = KeyEventTranslator.chord(for: event) else { return false }
        guard let command = command(forKeyDownIn: event.window, chord: chord) else {
            return editText(event, chord: chord)
        }
        Log.shortcuts.debug("Key \(chord.description, privacy: .public) → \(command.rawValue, privacy: .public)")
        router.perform(command, chord: chord)
        return true
    }

    /// Runs the command a chord is bound to, as if the key had been pressed in the file list
    /// (the filter box hands Tab back this way).
    @discardableResult
    func performCommand(boundTo chord: KeyChord) -> Bool {
        guard let command = keymap.command(for: chord) else { return false }
        router.perform(command, chord: chord)
        return true
    }

    /// Cmd+A/C/X/V/Z typed in a text field (rename, path bar, filter box, the Find sheet, ...)
    /// while a command uses that chord: the Edit menu item that would send its editing action
    /// doesn't carry the shortcut then, so send the action here. Returns true when sent.
    private func editText(_ event: NSEvent, chord: KeyChord) -> Bool {
        guard !keysBelongElsewhere, let window = event.window, Self.isEditingText(in: window),
              keymap.command(for: chord) != nil, let action = Self.editingAction(for: chord) else { return false }
        NSApp.sendAction(action, to: nil, from: nil)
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
