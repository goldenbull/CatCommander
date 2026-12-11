import AppKit
import CatCore

/// The dual-panel window and the root of the command chain: window commands here, then the
/// active panel, then its file list.
@MainActor
final class MainWindowController: NSWindowController, CommandHandler, PanelHost, NSToolbarDelegate {
    private let services: AppServices
    let leftPanel: PanelViewController
    let rightPanel: PanelViewController
    private let content: MainContentViewController
    private(set) var activePanel: PanelViewController
    private var firstResponderObservation: NSKeyValueObservation?

    init(services: AppServices) {
        self.services = services
        let home = services.registry.homeDirectory
        leftPanel = PanelViewController(side: .left, services: services, initialLocation: home)
        rightPanel = PanelViewController(side: .right, services: services, initialLocation: home)
        activePanel = leftPanel
        content = MainContentViewController(left: leftPanel, right: rightPanel)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "CatCommander"
        window.minSize = NSSize(width: 760, height: 420)
        window.contentViewController = content
        window.setContentSize(NSSize(width: 1280, height: 820))
        window.center()
        // Restores the last size/position on later launches (overrides the center() above).
        window.setFrameAutosaveName("MainWindow")
        super.init(window: window)

        leftPanel.host = self
        rightPanel.host = self
        setActivePanel(leftPanel)
        installToolbar(in: window)
        services.quickAccess.onChange = { [weak self] in
            self?.leftPanel.quickAccessDidChange()
            self?.rightPanel.quickAccessDidChange()
        }

        // Clicks move focus; the panel that receives it becomes active. Recording only - this
        // observer must never push focus itself (lesson 4 of the Avalonia version).
        firstResponderObservation = window.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.leftPanel.contains(window.firstResponder) { self.setActivePanel(self.leftPanel) }
                else if self.rightPanel.contains(window.firstResponder) { self.setActivePanel(self.rightPanel) }
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        activePanel.focusFileList()
    }

    var inactivePanel: PanelViewController { activePanel === leftPanel ? rightPanel : leftPanel }

    private func setActivePanel(_ panel: PanelViewController) {
        guard panel !== activePanel || !panel.isActive else { return }
        activePanel = panel
        leftPanel.isActive = panel === leftPanel
        rightPanel.isActive = panel === rightPanel
    }

    func apply(config: AppConfig, keymap: Keymap) {
        window?.toolbar?.items.forEach { item in
            if let command = Command(rawValue: item.itemIdentifier.rawValue) {
                item.toolTip = command.title + services.shortcutHint(for: command)
            }
        }
    }

    func showNotice(_ message: String) {
        content.banner.show(message)
    }

    /// Persistent hint in the left status bar while system shortcuts lack their permission.
    func showInterceptionHint(_ visible: Bool, action: @escaping () -> Void) {
        leftPanel.statusBar.showHint(visible ? "System shortcuts off" : nil,
                                     tooltip: "CatCommander needs the Accessibility permission to handle keys the system takes first (Ctrl+arrows, F3/F4). Click to set it up.",
                                     action: action)
    }

    // MARK: - PanelHost

    func panelRequestsActivation(_ panel: PanelViewController) {
        setActivePanel(panel)
        panel.focusFileList()
    }

    // MARK: - CommandHandler

    func canPerform(_ command: Command) -> Bool {
        switch command {
        case .switchPanel: return true
        case .openCurrentFolderInLeftPanel:
            return activePanel === rightPanel && activePanel.fileList.currentEntry?.item.isDirectoryLike == true
        case .openCurrentFolderInRightPanel:
            return activePanel === leftPanel && activePanel.fileList.currentEntry?.item.isDirectoryLike == true
        default: return activePanel.canPerform(command)
        }
    }

    func isChecked(_ command: Command) -> Bool { activePanel.isChecked(command) }

    func perform(_ command: Command) -> Bool {
        switch command {
        case .switchPanel:
            setActivePanel(inactivePanel)
            activePanel.focusFileList()
            return true
        case .openCurrentFolderInLeftPanel, .openCurrentFolderInRightPanel:
            guard canPerform(command), let entry = activePanel.fileList.currentEntry else { return false }
            inactivePanel.openTab(location: entry.resource)
            return true
        default:
            return activePanel.perform(command)
        }
    }

    // MARK: - Toolbar

    private static let toolbarCommands: [Command] = [
        .goBackInHistory, .goForwardInHistory, .goBackToParentFolder,
        .copy, .move, .rename, .delete, .createDirectory,
        .openFind, .openBatchRename,
        .expandCurrentFolder, .toggleViewMode, .toggleHiddenFiles, .refresh,
    ]

    private static func symbol(for command: Command) -> String {
        switch command {
        case .goBackInHistory: "chevron.left"
        case .goForwardInHistory: "chevron.right"
        case .goBackToParentFolder: "arrow.up"
        case .copy: "doc.on.doc"
        case .move: "arrow.right.doc.on.clipboard"
        case .rename: "pencil"
        case .delete: "trash"
        case .createDirectory: "folder.badge.plus"
        case .openFind: "magnifyingglass"
        case .openBatchRename: "character.cursor.ibeam"
        case .expandCurrentFolder: "list.bullet.indent"
        case .toggleViewMode: "list.triangle"
        case .toggleHiddenFiles: "eye"
        case .refresh: "arrow.clockwise"
        default: "questionmark"
        }
    }

    private func installToolbar(in window: NSWindow) {
        let toolbar = NSToolbar(identifier: "MainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let ids = Self.toolbarCommands.map { NSToolbarItem.Identifier($0.rawValue) }
        return Array(ids[0..<3]) + [.space] + Array(ids[3..<8]) + [.space] + Array(ids[8..<10]) + [.flexibleSpace] + Array(ids[10...])
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.toolbarCommands.map { NSToolbarItem.Identifier($0.rawValue) } + [.space, .flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard let command = Command(rawValue: identifier.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = command.title
        item.paletteLabel = command.title
        item.toolTip = command.title + services.shortcutHint(for: command)
        item.image = NSImage(systemSymbolName: Self.symbol(for: command), accessibilityDescription: command.title)
        item.target = services.router
        item.action = #selector(CommandRouter.performCommand(_:))
        item.isBordered = true
        return item
    }
}

/// Split view of the two panels plus the notice banner overlay.
@MainActor
final class MainContentViewController: NSViewController {
    let banner = NoticeBanner()
    private let split = NSSplitViewController()

    init(left: PanelViewController, right: PanelViewController) {
        super.init(nibName: nil, bundle: nil)
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        split.splitView.autosaveName = "PanelSplit"
        for panel in [left, right] {
            let item = NSSplitViewItem(viewController: panel)
            item.minimumThickness = 300
            item.holdingPriority = .defaultLow
            split.addSplitViewItem(item)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 820))
        addChild(split)
        split.view.translatesAutoresizingMaskIntoConstraints = false
        banner.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(split.view)
        root.addSubview(banner)
        NSLayoutConstraint.activate([
            split.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            split.view.topAnchor.constraint(equalTo: root.topAnchor),
            split.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            banner.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            banner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            banner.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -28),
        ])
        view = root
    }
}
