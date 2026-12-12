import AppKit
import CatCore

/// A menu whose items show their shortcuts but shouldn't fire from the keyboard: bound keys
/// reach commands only through `KeyDispatcher`. AppKit doesn't always ask this method (it
/// matches shortcuts for sheets without it); `CommandRouter.validateMenuItem` is what makes
/// sure.
final class CommandMenu: NSMenu {
    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
}

/// Builds the menu bar from the command list; rebuilt whenever the keymap changes so the
/// displayed shortcuts always match the effective bindings.
@MainActor
enum MenuBuilder {
    static func build(keymap: Keymap, router: CommandRouter) -> NSMenu {
        let builder = Builder(keymap: keymap, router: router)
        let mainMenu = NSMenu()
        mainMenu.addItem(submenuItem(builder.appMenu()))
        mainMenu.addItem(submenuItem(builder.commandMenu("File", [
            [.goIntoCurrentFolder, .openWithDefaultApp, .enterItem, .revealInFinder, .showInfo],
            [.newTab, .closeTab],
            [.copy, .move, .rename, .delete, .deletePermanently, .createDirectory],
            [.copyFilesToClipboard, .cutFilesToClipboard, .pasteFiles, .pasteFilesAsMove],
            [.compress, .extractArchive],
            [.previewFile, .editFile, .openFind, .openBatchRename, .openTerminal],
        ])))
        mainMenu.addItem(submenuItem(builder.editMenu()))
        mainMenu.addItem(submenuItem(builder.commandMenu("Mark", [
            [.toggleMark, .selectAndMoveUp, .selectAndMoveDown],
            [.selectAll, .clearSelection, .reverseSelection],
            [.copyContainerPath, .copyItemNames, .copyItemPaths],
        ])))
        mainMenu.addItem(submenuItem(builder.commandMenu("View", [
            [.toggleViewMode, .toggleHiddenFiles],
            [.expandCurrentFolder, .expandSelectedFolders],
            [.sortByName, .sortByExtension, .sortBySize, .sortByDate],
            [.refresh],
        ])))
        mainMenu.addItem(submenuItem(builder.commandMenu("Go", [
            [.stepIntoFolder, .stepOutOfFolder, .goBackToParentFolder],
            [.goBackInHistory, .goForwardInHistory],
            [.gotoFirstItem, .gotoLastItem, .pageUp, .pageDown],
            [.goHome, .focusPathBar, .showFavorites, .showHistory],
        ])))
        mainMenu.addItem(submenuItem(builder.commandMenu("Panels", [
            [.switchPanel, .switchTabInSamePanel, .switchTabInSamePanelBackwards],
            [.openSelectedFolderInNewTab, .openCurrentFolderInLeftPanel, .openCurrentFolderInRightPanel],
        ])))
        let windowMenu = builder.windowMenu()
        mainMenu.addItem(submenuItem(windowMenu))
        NSApp.windowsMenu = windowMenu
        return mainMenu
    }

    /// A menu item that performs `command` and shows its first shortcut.
    static func commandItem(_ command: Command, title: String? = nil, keymap: Keymap, router: CommandRouter) -> NSMenuItem {
        let item = NSMenuItem(title: title ?? command.title, action: #selector(CommandRouter.performCommand(_:)), keyEquivalent: "")
        item.target = router
        item.representedObject = command.rawValue
        if let chord = keymap.primaryChord(for: command) {
            let equivalent = KeyEventTranslator.menuKeyEquivalent(for: chord)
            item.keyEquivalent = equivalent.key
            item.keyEquivalentModifierMask = equivalent.modifiers
        }
        return item
    }

    private static func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    @MainActor
    private struct Builder {
        let keymap: Keymap
        let router: CommandRouter

        var appName: String {
            Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "CatCommander"
        }

        func commandItem(_ command: Command) -> NSMenuItem {
            MenuBuilder.commandItem(command, keymap: keymap, router: router)
        }

        func commandMenu(_ title: String, _ groups: [[Command]]) -> NSMenu {
            let menu = CommandMenu(title: title)
            for (index, group) in groups.enumerated() {
                if index > 0 { menu.addItem(.separator()) }
                group.forEach { menu.addItem(commandItem($0)) }
            }
            return menu
        }

        /// Standard AppKit item; its usual shortcut is dropped when the keymap uses that chord
        /// for a command (e.g. Cmd+M, which TC users know as batch rename).
        func standardItem(_ title: String, _ action: Selector, _ chord: String) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            if let parsed = try? KeyChord.parse(chord), keymap.command(for: parsed) == nil {
                let equivalent = KeyEventTranslator.menuKeyEquivalent(for: parsed)
                item.keyEquivalent = equivalent.key
                item.keyEquivalentModifierMask = equivalent.modifiers
            }
            return item
        }

        func appMenu() -> NSMenu {
            let menu = NSMenu(title: appName)
            // Nil target: reaches the app delegate, which adds the GitHub link.
            menu.addItem(withTitle: "About \(appName)", action: #selector(AppDelegate.showAboutPanel(_:)), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(commandItem(.openConfigFolder))
            menu.addItem(commandItem(.reloadConfig))
            menu.addItem(commandItem(.showShortcuts))
            menu.addItem(.separator())
            let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: "")
            let servicesMenu = NSMenu(title: "Services")
            services.submenu = servicesMenu
            NSApp.servicesMenu = servicesMenu
            menu.addItem(services)
            menu.addItem(.separator())
            menu.addItem(standardItem("Hide \(appName)", #selector(NSApplication.hide(_:)), "Cmd+H"))
            menu.addItem(standardItem("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "Cmd+Opt+H"))
            menu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(standardItem("Quit \(appName)", #selector(NSApplication.terminate(_:)), "Cmd+Q"))
            return menu
        }

        /// Text editing only. A chord a command uses (Cmd+A for Mark All, Cmd+C for Copy Files)
        /// stays on the command's item: macOS shows a shortcut on only one of two items that share
        /// it. While a text field is editing, `KeyDispatcher` sends such chords to the field.
        func editMenu() -> NSMenu {
            let menu = NSMenu(title: "Edit")
            menu.addItem(standardItem("Undo", Selector(("undo:")), "Cmd+Z"))
            menu.addItem(standardItem("Redo", Selector(("redo:")), "Cmd+Shift+Z"))
            menu.addItem(.separator())
            menu.addItem(standardItem("Cut", #selector(NSText.cut(_:)), "Cmd+X"))
            menu.addItem(standardItem("Copy", #selector(NSText.copy(_:)), "Cmd+C"))
            menu.addItem(standardItem("Paste", #selector(NSText.paste(_:)), "Cmd+V"))
            menu.addItem(standardItem("Select All", #selector(NSText.selectAll(_:)), "Cmd+A"))
            return menu
        }

        func windowMenu() -> NSMenu {
            let menu = NSMenu(title: "Window")
            menu.addItem(standardItem("Minimize", #selector(NSWindow.performMiniaturize(_:)), "Cmd+M"))
            menu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
            return menu
        }
    }
}
