import AppKit
import CatCore

enum PanelSide {
    case left, right
}

@MainActor
protocol PanelHost: AnyObject {
    /// The user acted on this panel through a control that doesn't take focus (quick-access
    /// buttons, tab headers): make it the active panel and focus its list.
    func panelRequestsActivation(_ panel: PanelViewController)
    /// Files changed through this panel: the other panel may show the same folder.
    func panelDidModifyFiles(_ panel: PanelViewController)
    /// Tabs were opened, closed, switched or moved to another folder (the session to save).
    func panelTabsDidChange(_ panel: PanelViewController)
}

/// One side of the dual-panel window: tab bar, path bar, file list, filter box, status bar.
@MainActor
final class PanelViewController: NSViewController, CommandHandler, FileListDelegate, NSTextFieldDelegate {
    let side: PanelSide
    private let services: AppServices
    weak var host: PanelHost?

    private(set) var tabs: [TabModel] = []
    private(set) var activeTab: TabModel!

    private let tabBar = TabBarView()
    let pathBar = PathBarView()
    let fileList: FileListViewController
    let statusBar = StatusBarView()
    private let filterBar = FilterBarView()
    /// The `.*` button: normal (all space-separated words) or regular expression. Belongs to
    /// the panel, so it outlives the filter text, which every new folder clears.
    private var filterMode: NameFilter.Mode = .terms
    private var folderPopover: NSPopover?
    /// Restored tabs that point into an archive: they start in the archive's folder and open
    /// the address once the panel loads (it may ask for a password).
    private var pendingRestores: [UUID: (address: String, treeMode: Bool)] = [:]

    var isActive = false {
        didSet { pathBar.isActive = isActive }
    }

    /// Opens the tabs of a saved session, or one tab in the home folder.
    init(side: PanelSide, services: AppServices, session: WindowSession.Panel?) {
        self.side = side
        self.services = services
        self.fileList = FileListViewController(services: services, side: side)
        super.init(nibName: nil, bundle: nil)
        let home = services.registry.homeDirectory
        guard let session, !session.tabs.isEmpty else {
            tabs = [makeTab(location: home)]
            activeTab = tabs[0]
            return
        }
        tabs = session.tabs.map { saved in
            // A removed folder reopens at its nearest existing parent.
            let start = WindowSession.startFolder(for: saved.address)
            let location = start.map { ResourceRef(services.registry.local, $0.folder) } ?? home
            let tab = makeTab(location: location) { tab in
                tab.showHidden = saved.showHidden
                if start?.isExact == true, saved.treeMode { tab.viewMode = .tree }
            }
            if let start, !start.isExact, saved.address.contains("!") {
                pendingRestores[tab.id] = (saved.address, saved.treeMode)
            }
            return tab
        }
        activeTab = tabs[session.activeIndex]
    }

    /// The tabs to save, so the next launch reopens them.
    var session: WindowSession.Panel {
        WindowSession.Panel(
            tabs: tabs.map { tab in
                WindowSession.Tab(address: pendingRestores[tab.id]?.address ?? tab.restorableAddress,
                                  showHidden: tab.showHidden,
                                  treeMode: tab.viewMode == .tree)
            },
            activeTab: tabs.firstIndex { $0 === activeTab } ?? 0)
    }

    private func loadRestoredTab(_ tab: TabModel) async {
        await tab.navigate(to: tab.location ?? services.registry.homeDirectory)
        guard let pending = pendingRestores.removeValue(forKey: tab.id) else { return }
        if await tab.navigate(toAddress: pending.address), pending.treeMode,
           tab.location?.provider.supportsTreeMode == true {
            tab.viewMode = .tree
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let separators = (0..<2).map { _ in NSBox() }
        separators.forEach { $0.boxType = .separator }

        addChild(fileList)
        fileList.delegate = self
        filterBar.isHidden = true
        filterBar.field.delegate = self
        filterBar.onToggleMode = { [weak self] in self?.toggleFilterMode() }
        let stack = NSStackView(views: [tabBar, pathBar, separators[0], fileList.view, filterBar, separators[1], statusBar])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.distribution = .fill
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        fileList.view.setContentHuggingPriority(.defaultLow, for: .vertical)
        stack.frame = NSRect(x: 0, y: 0, width: 600, height: 700)
        view = stack

        wireControls()
        showActiveTab()
        // The active tab first, so the visible list fills before the others load.
        for tab in [activeTab!] + tabs.filter({ $0 !== activeTab }) {
            Task { await loadRestoredTab(tab) }
        }
    }

    private func wireControls() {
        tabBar.onSelect = { [weak self] id in self?.selectTab(id: id) }
        tabBar.onClose = { [weak self] id in self?.closeTab(id: id) }
        tabBar.onNewTab = { [weak self] in self?.newTab() }
        pathBar.onSubmit = { [weak self] text in
            guard let self else { return }
            Task {
                if await self.activeTab.navigate(toAddress: text) { self.fileList.focus() }
            }
        }
        pathBar.onCancel = { [weak self] in self?.fileList.focus() }
        pathBar.onBrowse = { [weak self] anchor in self?.showFolderBrowser(from: anchor) }
        pathBar.onHistory = { [weak self] anchor in self?.showHistoryMenu(from: anchor) }
    }

    /// Opens `address` in the active tab and gives this panel the keyboard (quick-access bar,
    /// Favorites menu).
    func go(toAddress address: String) {
        host?.panelRequestsActivation(self)
        Task {
            await activeTab.navigate(toAddress: address)
            fileList.focus()
        }
    }

    func focusFileList() { fileList.focus() }

    /// Whether `responder` lives inside this panel (used to track the active panel on clicks).
    func contains(_ responder: NSResponder?) -> Bool {
        var current = responder
        while let view = current as? NSView {
            if view === self.view { return true }
            current = view.superview
        }
        // The address field's editor is a window-owned NSTextView whose delegate is the field.
        if let textView = responder as? NSTextView, let field = textView.delegate as? NSView {
            return contains(field)
        }
        return false
    }

    // MARK: - Tabs

    /// `configure` runs before the tab reports changes (the panel's views may not exist yet).
    private func makeTab(location: ResourceRef, configure: (TabModel) -> Void = { _ in }) -> TabModel {
        let tab = TabModel(services: services, location: location)
        configure(tab)
        tab.onChange = { [weak self] tab, change in self?.tabDidChange(tab, change) }
        return tab
    }

    private func tabDidChange(_ tab: TabModel, _ change: TabModel.Change) {
        updateTabBar()
        guard tab === activeTab else { return }
        pathBar.show(address: tab.address)
        // Streamed batches update the status through the file list's throttled refresh.
        if change != .entriesAppended { updateStatus() }
        fileList.tabDidChange(change)
        // The filter was cleared from outside the box (a new folder, Esc/Unmark All from the
        // menu): stop typing it. Typing never leaves text in the box without a filter.
        if !tab.hasFilter, filterBar.isEditing, change == .listingChanged || !filterBar.field.stringValue.isEmpty {
            filterBar.field.stringValue = ""
            fileList.focus()
        }
        updateFilterBar()
    }

    private func updateTabBar() {
        tabBar.update(items: tabs.map { TabBarView.Item(id: $0.id, title: $0.title, tooltip: $0.address) }, activeID: activeTab.id)
        host?.panelTabsDidChange(self)
    }

    private func showActiveTab() {
        // Switching tabs starts every tab unfiltered.
        if filterBar.isEditing { fileList.focus() }
        tabs.forEach { $0.clearFilter() }
        updateTabBar()
        pathBar.show(address: activeTab.address)
        updateStatus()
        fileList.tab = activeTab
        updateFilterBar()
    }

    @discardableResult
    func openTab(location: ResourceRef, select: ResourceRef? = nil, activate: Bool = true) -> TabModel {
        let tab = makeTab(location: location)
        tabs.insert(tab, at: (tabs.firstIndex { $0 === activeTab } ?? tabs.count - 1) + 1)
        if activate {
            activeTab = tab
            showActiveTab()
        } else {
            updateTabBar()
        }
        Task { await tab.navigate(to: location, select: select) }
        return tab
    }

    func newTab() {
        openTab(location: activeTab.location ?? services.registry.homeDirectory)
        host?.panelRequestsActivation(self)
    }

    func selectTab(id: UUID) {
        guard let tab = tabs.first(where: { $0.id == id }) else { return }
        if tab !== activeTab {
            activeTab = tab
            showActiveTab()
        }
        host?.panelRequestsActivation(self)
    }

    /// A panel always keeps one tab: closing the last one resets it to the home folder.
    func closeTab(id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if tabs.count == 1 {
            Task { await tabs[0].navigate(to: services.registry.homeDirectory) }
            return
        }
        let closing = tabs.remove(at: index)
        _ = closing.cancelLoading()
        if closing === activeTab {
            activeTab = tabs[max(0, index - 1)]
            showActiveTab()
        } else {
            updateTabBar()
        }
    }

    private func cycleTab(by offset: Int) {
        guard let index = tabs.firstIndex(where: { $0 === activeTab }), tabs.count > 1 else { return }
        activeTab = tabs[(index + offset + tabs.count) % tabs.count]
        showActiveTab()
        fileList.focus()
    }

    // MARK: - Popups

    private func showFolderBrowser(from anchor: NSView) {
        host?.panelRequestsActivation(self)
        let start = activeTab.location?.localURL?.path(percentEncoded: false) ?? services.registry.homeDirectory.path
        let controller = FolderBrowserController(startPath: start, showHidden: activeTab.showHidden)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        controller.onChoose = { [weak self, weak popover] path in
            popover?.close()
            guard let self else { return }
            Task {
                await self.activeTab.navigate(toAddress: path)
                self.fileList.focus()
            }
        }
        folderPopover = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    private func showHistoryMenu(from anchor: NSView) {
        let menu = NSMenu()
        for address in activeTab.history.recent {
            let item = NSMenuItem(title: address, action: #selector(historyItemChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = address
            item.state = address == activeTab.address ? .on : .off
            menu.addItem(item)
        }
        if menu.items.isEmpty {
            menu.addItem(withTitle: "No Recent Folders", action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.maxY + 4), in: anchor)
    }

    @objc private func historyItemChosen(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        Task {
            await activeTab.navigate(toAddress: address)
            fileList.focus()
        }
    }

    /// Cmd+D: the commonly used folders, the user's own folders, then adding or removing the
    /// current folder. The current folder is checked wherever it appears.
    private func showFavoritesMenu() {
        let menu = NSMenu()
        let current = activeTab.location
        let currentPath = current?.localURL?.path(percentEncoded: false).trimmingSuffix("/")
        let currentAddress = current?.externalAddress

        for entry in services.quickAccess.entries {
            let item = favoritesItem(title: entry.name, address: entry.path, symbol: entry.symbol)
            item.state = entry.path.trimmingSuffix("/") == currentPath ? .on : .off
            menu.addItem(item)
        }

        let favorites = services.favorites.folders
        if !favorites.isEmpty {
            menu.addItem(.separator())
            for favorite in favorites {
                let item = favoritesItem(title: favorite.name, address: favorite.address, symbol: "star")
                item.state = currentAddress.map { FavoriteFolders(folders: [favorite]).contains(address: $0) } == true ? .on : .off
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())
        if let current {
            let included = services.favorites.contains(address: current.externalAddress)
            let name = current.name.isEmpty ? current.externalAddress : current.name
            let toggle = NSMenuItem(title: included ? "Remove “\(name)” from Favorites" : "Add “\(name)” to Favorites",
                                    action: #selector(toggleCurrentFavorite(_:)), keyEquivalent: "")
            toggle.image = NSImage(systemSymbolName: included ? "minus.circle" : "plus.circle", accessibilityDescription: nil)
            toggle.target = self
            toggle.representedObject = !included
            menu.addItem(toggle)
        } else {
            // An expansion (Cmd+B) has no single folder to add.
            let none = NSMenuItem(title: "Add Current Folder to Favorites", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        menu.popUp(positioning: menu.items.first, at: NSPoint(x: 8, y: pathBar.bounds.maxY), in: pathBar)
    }

    private func favoritesItem(title: String, address: String, symbol: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(favoriteChosen(_:)), keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.target = self
        item.representedObject = address
        item.toolTip = address
        return item
    }

    @objc private func favoriteChosen(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        go(toAddress: address)
    }

    @objc private func toggleCurrentFavorite(_ sender: NSMenuItem) {
        guard let include = sender.representedObject as? Bool, let current = activeTab.location else { return }
        services.setFavorite(current, included: include)
    }

    // MARK: - FileListDelegate

    func fileListOpenInNewTab(_ location: ResourceRef) {
        openTab(location: location)
    }

    func fileListStateDidChange() {
        updateStatus()
    }

    func fileListDidModifyFiles() {
        host?.panelDidModifyFiles(self)
    }

    // MARK: - Quick filter

    /// Modes: browsing (the list has the keyboard), renaming (a name cell is a text field) and
    /// filter editing (the filter box has it). A printable key in browsing mode opens the
    /// filter box with that character; every edit filters at once. Enter or Esc go back to
    /// browsing with the filter kept; Esc while browsing clears it (`clearSelection`).
    func fileListDidStartTyping(_ event: NSEvent) {
        beginFilterEditing()
        // Hand the key itself to the field editor, so input methods (Pinyin, ...) see it too.
        filterBar.field.currentEditor()?.keyDown(with: event)
    }

    private func beginFilterEditing() {
        guard !filterBar.isEditing else { return }
        filterBar.field.stringValue = activeTab.filterText
        filterBar.isHidden = false
        view.window?.makeFirstResponder(filterBar.field)
        // Typing again continues the current filter rather than replacing it.
        let end = (filterBar.field.stringValue as NSString).length
        filterBar.field.currentEditor()?.selectedRange = NSRange(location: end, length: 0)
        updateFilterBar()
    }

    /// Enter / Esc in the box: back to the list, the filter stays.
    private func endFilterEditing() {
        activeTab.setFilter(filterBar.field.stringValue, mode: filterMode)
        fileList.focus()
        updateFilterBar()
    }

    private func updateFilterBar() {
        guard isViewLoaded else { return }
        let editing = filterBar.isEditing
        if !editing { filterBar.field.stringValue = activeTab.filterText }
        filterBar.isHidden = !editing && !activeTab.hasFilter
        filterBar.show(mode: filterMode, error: activeTab.filterError)
        filterBar.showCount(shown: activeTab.visibleEntries.count, total: activeTab.unfilteredCount)
    }

    /// The `.*` button: same text, other matching; the keyboard stays where it was.
    private func toggleFilterMode() {
        filterMode = filterMode == .terms ? .regex : .terms
        let text = filterBar.isEditing ? filterBar.field.stringValue : activeTab.filterText
        activeTab.setFilter(text, mode: filterMode)
        updateFilterBar()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSTextField === filterBar.field else { return }
        // Mid-composition (an input method's marked text) isn't what the user means yet.
        if let editor = filterBar.field.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        activeTab.setFilter(filterBar.field.stringValue, mode: filterMode)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard notification.object as? NSTextField === filterBar.field else { return }
        // Focus moved elsewhere (a click on the list): keep what was typed.
        activeTab.setFilter(filterBar.field.stringValue, mode: filterMode)
        updateFilterBar()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === filterBar.field else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:)):
            endFilterEditing()
        case #selector(NSResponder.moveUp(_:)):
            fileList.moveCursor(by: -1)
        case #selector(NSResponder.moveDown(_:)):
            fileList.moveCursor(by: 1)
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)):
            fileList.moveCursorByPage(-1)
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)):
            fileList.moveCursorByPage(1)
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            // Leave the box, then let Tab do what it does in the list (switch panels).
            endFilterEditing()
            let chord = KeyChord(.tab, selector == #selector(NSResponder.insertBacktab(_:)) ? .shift : [])
            if let command = services.keymap.command(for: chord) { services.router.perform(command, chord: chord) }
        default:
            return false
        }
        return true
    }

    /// Re-reads the active tab after a file operation; `select` moves the cursor.
    func refreshActiveTab(select: ResourceRef? = nil) {
        Task { await activeTab.refresh(select: select) }
    }

    private func updateStatus() {
        statusBar.update(tab: activeTab, marked: fileList.markedSummary)
    }

    // MARK: - CommandHandler

    private static let panelCommands: Set<Command> = [
        .newTab, .closeTab, .switchTabInSamePanel, .switchTabInSamePanelBackwards, .focusPathBar, .showFavorites, .showHistory,
        .goHome, .refresh, .goBackInHistory, .goForwardInHistory, .toggleHiddenFiles, .toggleViewMode,
        .sortByName, .sortByExtension, .sortBySize, .sortByDate,
    ]

    func canPerform(_ command: Command) -> Bool {
        guard Self.panelCommands.contains(command) else { return fileList.canPerform(command) }
        switch command {
        case .switchTabInSamePanel, .switchTabInSamePanelBackwards: return tabs.count > 1
        case .goBackInHistory: return activeTab.canGoBackInHistory
        case .goForwardInHistory: return activeTab.canGoForwardInHistory
        case .toggleViewMode: return !activeTab.isExpanded && activeTab.location?.provider.supportsTreeMode == true
        default: return true
        }
    }

    func isChecked(_ command: Command) -> Bool {
        switch command {
        case .toggleHiddenFiles: activeTab.showHidden
        case .toggleViewMode: activeTab.viewMode == .tree
        case .sortByName: activeTab.sortOrder.key == .name
        case .sortByExtension: activeTab.sortOrder.key == .ext
        case .sortBySize: activeTab.sortOrder.key == .size
        case .sortByDate: activeTab.sortOrder.key == .modified
        default: fileList.isChecked(command)
        }
    }

    func perform(_ command: Command) -> Bool {
        guard Self.panelCommands.contains(command) else { return fileList.perform(command) }
        guard canPerform(command) else { return false }
        let tab = activeTab!
        switch command {
        case .newTab: newTab()
        case .closeTab: closeTab(id: tab.id)
        case .switchTabInSamePanel: cycleTab(by: 1)
        case .switchTabInSamePanelBackwards: cycleTab(by: -1)
        case .focusPathBar: pathBar.beginEditing()
        case .showFavorites: showFavoritesMenu()
        case .showHistory: pathBar.openHistory()
        case .goHome: Task { await tab.navigate(to: services.registry.homeDirectory) }
        case .refresh: Task { await tab.refresh() }
        case .goBackInHistory: Task { await tab.goBackInHistory() }
        case .goForwardInHistory: Task { await tab.goForwardInHistory() }
        case .toggleHiddenFiles: tab.showHidden.toggle()
        case .toggleViewMode: tab.viewMode = tab.viewMode == .list ? .tree : .list
        case .sortByName: sort(by: .name)
        case .sortByExtension: sort(by: .ext)
        case .sortBySize: sort(by: .size)
        case .sortByDate: sort(by: .modified)
        default: return false
        }
        return true
    }

    /// Same key again flips the direction (TC behaviour).
    func sort(by key: SortKey) {
        let current = activeTab.sortOrder
        activeTab.sortOrder = current.key == key
            ? FileSortOrder(key: key, ascending: !current.ascending)
            : FileSortOrder(key: key, ascending: key == .name || key == .ext)
    }
}
