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
    private lazy var fileOperations = FileOperationsUI(window: window)
    /// Kept between searches so the last pattern comes back.
    private lazy var findSheet = FindSheet()
    /// The open tabs, saved shortly after each change and on quit, restored on launch.
    private static let sessionKey = "WindowSession"
    private var sessionSave: Task<Void, Never>?
    /// A copy, move, paste, delete or new folder is under way (asking, then running). File
    /// operations go one at a time: the progress sheet only appears after a moment, and a
    /// second F5 or F8 in that moment would start another on the same files.
    private var operationRunning = false

    init(services: AppServices) {
        self.services = services
        let session = WindowSession.decode(UserDefaults.standard.data(forKey: Self.sessionKey))
        leftPanel = PanelViewController(side: .left, services: services, session: session?.left)
        rightPanel = PanelViewController(side: .right, services: services, session: session?.right)
        activePanel = session?.rightIsActive == true ? rightPanel : leftPanel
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
        setActivePanel(activePanel)
        installToolbar(in: window)
        content.quickAccessBar.update(entries: services.quickAccess.entries)
        content.quickAccessBar.onSelect = { [weak self] entry in
            self?.activePanel.go(toAddress: entry.path)
        }
        services.quickAccess.onChange = { [weak self] in
            guard let self else { return }
            content.quickAccessBar.update(entries: services.quickAccess.entries)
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
        // Showing the window focuses its first list, which would make the left panel active.
        let panel = activePanel
        super.showWindow(sender)
        setActivePanel(panel)
        panel.focusFileList()
    }

    var inactivePanel: PanelViewController { activePanel === leftPanel ? rightPanel : leftPanel }

    private func setActivePanel(_ panel: PanelViewController) {
        guard panel !== activePanel || !panel.isActive else { return }
        activePanel = panel
        leftPanel.isActive = panel === leftPanel
        rightPanel.isActive = panel === rightPanel
        scheduleSessionSave()
    }

    // MARK: - Session

    private func scheduleSessionSave() {
        sessionSave?.cancel()
        sessionSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveSession()
        }
    }

    func saveSession() {
        sessionSave?.cancel()
        sessionSave = nil
        let session = WindowSession(left: leftPanel.session, right: rightPanel.session,
                                    rightIsActive: activePanel === rightPanel)
        do {
            UserDefaults.standard.set(try session.encoded(), forKey: Self.sessionKey)
        } catch {
            Log.app.error("Cannot save the open tabs: \(error.localizedDescription, privacy: .public)")
        }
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

    /// A warning across the top of the window while system shortcuts lack their permission.
    func showInterceptionHint(_ visible: Bool, action: @escaping () -> Void) {
        content.warningBar.show(
            visible ? "System shortcuts are off: Ctrl+arrows, F3 and F4 go to macOS instead of CatCommander." : nil,
            buttonTitle: "Turn On…",
            toolTip: "CatCommander needs the Accessibility permission to handle keys the system takes first.",
            action: action)
    }

    // MARK: - PanelHost

    func panelRequestsActivation(_ panel: PanelViewController) {
        setActivePanel(panel)
        panel.focusFileList()
    }

    func panelDidModifyFiles(_ panel: PanelViewController) {
        (panel === leftPanel ? rightPanel : leftPanel).refreshActiveTab()
    }

    func panelTabsDidChange(_ panel: PanelViewController) {
        scheduleSessionSave()
    }

    // MARK: - CommandHandler

    /// Commands that start a file operation; one runs at a time.
    private static let operationCommands: Set<Command> = [
        .copy, .move, .delete, .deletePermanently, .createDirectory, .pasteFiles, .pasteFilesAsMove,
        .compress, .extractArchive,
    ]

    func canPerform(_ command: Command) -> Bool {
        if operationRunning && Self.operationCommands.contains(command) { return false }
        switch command {
        case .switchPanel: return true
        case .openCurrentFolderInLeftPanel:
            return activePanel === rightPanel && activePanel.fileList.currentEntry?.item.isDirectoryLike == true
        case .openCurrentFolderInRightPanel:
            return activePanel === leftPanel && activePanel.fileList.currentEntry?.item.isDirectoryLike == true
        case .copy:
            // Local items, or archive entries (extracted on the way).
            let entries = activePanel.fileList.targetEntries
            return !entries.isEmpty && entries.allSatisfy { Self.isLocal($0) || $0.resource.provider is any ExtractingProvider }
        case .move, .delete, .deletePermanently:
            let entries = activePanel.fileList.targetEntries
            return !entries.isEmpty && entries.allSatisfy(Self.isLocal)
        case .createDirectory:
            return activePanel.activeTab.location.map { $0.provider is LocalFileSystemProvider } ?? false
        case .copyFilesToClipboard, .cutFilesToClipboard:
            let entries = activePanel.fileList.targetEntries
            return !entries.isEmpty && entries.allSatisfy(Self.isLocal)
        case .pasteFiles, .pasteFilesAsMove:
            return pasteFolder != nil && FileClipboard.hasFiles
        case .compress:
            let entries = activePanel.fileList.targetEntries
            return !entries.isEmpty && entries.allSatisfy(Self.isLocal) && !services.registry.archiveWriters.isEmpty
        case .extractArchive:
            let entries = activePanel.fileList.targetEntries
            return !entries.isEmpty && entries.allSatisfy(isArchive) && !extractChoices(for: entries).isEmpty
        case .openTerminal:
            return terminalFolder != nil
        case .openFind:
            return findRoot != nil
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
        case .copy, .move:
            guard canPerform(command) else { return false }
            transfer(command == .copy ? .copy : .move)
            return true
        case .delete, .deletePermanently:
            guard canPerform(command) else { return false }
            delete(permanently: command == .deletePermanently)
            return true
        case .createDirectory:
            guard canPerform(command) else { return false }
            createDirectory()
            return true
        case .copyFilesToClipboard, .cutFilesToClipboard:
            guard canPerform(command) else { return false }
            let entries = activePanel.fileList.targetEntries
            FileClipboard.write(entries.compactMap(\.resource.localURL), cut: command == .cutFilesToClipboard)
            let what = entries.count == 1 ? "“\(entries[0].item.name)”" : "\(entries.count) items"
            services.notify(command == .cutFilesToClipboard ? "Cut \(what); paste to move" : "Copied \(what)")
            return true
        case .pasteFiles, .pasteFilesAsMove:
            guard canPerform(command) else { return false }
            paste(asMove: command == .pasteFilesAsMove)
            return true
        case .compress:
            guard canPerform(command) else { return false }
            compress()
            return true
        case .extractArchive:
            guard canPerform(command) else { return false }
            extract()
            return true
        case .openTerminal:
            guard let folder = terminalFolder else { return false }
            openTerminal(in: folder)
            return true
        case .openFind:
            guard let root = findRoot, let window else { return false }
            findSheet.begin(in: root, on: window) { [weak self] entry in
                self?.locate(entry)
            }
            return true
        default:
            return activePanel.perform(command)
        }
    }

    // MARK: - File operations

    private static func isLocal(_ entry: ListingEntry) -> Bool {
        entry.resource.provider is LocalFileSystemProvider
    }

    /// Runs one file operation, keeping others unavailable until it's done.
    private func runOperation(_ body: @escaping @MainActor () async -> Void) {
        operationRunning = true
        Task { [self] in
            defer { operationRunning = false }
            await body()
        }
    }

    /// F5/F6: marked items (or the cursor's) into the other panel's folder, or wherever the
    /// dialog says.
    private func transfer(_ kind: TransferKind) {
        let source = activePanel, other = inactivePanel
        let entries = source.fileList.targetEntries
        var suggested = other.activeTab.location.flatMap { $0.provider is LocalFileSystemProvider ? $0.path : nil } ?? ""
        if !suggested.isEmpty, !suggested.hasSuffix("/") { suggested += "/" }
        runOperation { [self] in
            guard let typed = await fileOperations.askTarget(kind: kind, sources: entries, suggested: suggested) else { return }
            do {
                let count = entries.count
                let target = try await offMainThread { try TransferTarget.resolve(typed: typed, sourceCount: count) }
                let transfer = FileTransfer(kind: kind, sources: entries.map(\.resource), target: target)
                try transfer.validate()
                let result = try await fileOperations.run(transfer)
                // TC: what arrived is unmarked; what was skipped stays marked for another try.
                source.fileList.unmark(result.completed)
                if result.cancelled {
                    services.notify("\(kind.verb) cancelled")
                } else if result.skipped > 0 {
                    services.notify("\(result.skipped) item\(result.skipped == 1 ? "" : "s") skipped")
                }
            } catch {
                services.notify(error.localizedDescription)
            }
            source.refreshActiveTab()
            other.refreshActiveTab()
        }
    }

    /// Where Cmd+V puts files: the active panel's folder on disk (not an archive or expansion).
    private var pasteFolder: URL? {
        guard let location = activePanel.activeTab.location, location.provider is LocalFileSystemProvider else { return nil }
        return location.localURL
    }

    /// Cmd+V: copies the clipboard's files (Finder's Copy, or Cmd+C here) into the active folder;
    /// Opt+Cmd+V, or Cmd+V after Cmd+X here, moves them. No dialog, as in Finder; conflicts and
    /// errors still ask. A copy of something already in this folder is a duplicate named like
    /// Finder's ("name copy"); moving it here does nothing. The cursor lands on the first
    /// pasted item.
    private func paste(asMove: Bool) {
        let panel = activePanel, other = inactivePanel
        guard let folder = pasteFolder, let location = panel.activeTab.location else { return }
        let clipboard = FileClipboard.read()
        guard !clipboard.urls.isEmpty else { return }
        let kind: TransferKind = asMove || clipboard.isCut ? .move : .copy
        let local = services.registry.local
        let sources = clipboard.urls.map { local.ref($0) }
        let folderPath = LocalFileSystemProvider.path(of: folder)
        let here = sources.filter { VirtualPath.parent(of: $0.path) == folderPath }
        let elsewhere = sources.filter { VirtualPath.parent(of: $0.path) != folderPath }
        guard kind == .copy || !elsewhere.isEmpty else {
            services.notify("Already in this folder")
            return
        }
        runOperation { [self] in
            var select: ResourceRef?
            var skipped = 0
            var cancelled = false
            do {
                // One transfer for everything from other folders, then one per duplicate (each
                // needs its own name, worked out just before it runs).
                var transfers: [() -> FileTransfer] = []
                if !elsewhere.isEmpty {
                    transfers.append { FileTransfer(kind: kind, sources: elsewhere, target: TransferTarget(directory: folder)) }
                }
                if kind == .copy {
                    for source in here {
                        transfers.append {
                            let name = FileNames.duplicateName(of: source.name, in: folder)
                            return FileTransfer(kind: .copy, sources: [source], target: TransferTarget(directory: folder, newName: name))
                        }
                    }
                }
                // Coordinated, as Finder pastes: an app still providing a file (Windows App
                // fetches it from the remote PC) finishes writing it first.
                try await FileCoordination.access(clipboard.urls, forMoving: kind == .move) { [self] in
                    for make in transfers {
                        let transfer = make()
                        try transfer.validate()
                        let result = try await fileOperations.run(transfer)
                        skipped += result.skipped
                        if select == nil, let first = result.completed.first {
                            select = ResourceRef(location.provider, VirtualPath.join(location.path, transfer.target.newName ?? first.name))
                        }
                        if result.cancelled {
                            cancelled = true
                            services.notify("\(kind.verb) cancelled")
                            break
                        }
                    }
                }
                // A cut is used up once moved; the files are no longer where the clipboard says.
                if kind == .move, clipboard.isCut, !cancelled { FileClipboard.clearCut() }
                if skipped > 0 { services.notify("\(skipped) item\(skipped == 1 ? "" : "s") skipped") }
            } catch {
                services.notify(error.localizedDescription)
            }
            panel.refreshActiveTab(select: select)
            other.refreshActiveTab()
        }
    }

    /// F8: to the Trash; Shift+F8: deleted for good. Both ask first.
    private func delete(permanently: Bool) {
        let panel = activePanel, other = inactivePanel
        let entries = panel.fileList.targetEntries
        runOperation { [self] in
            guard await fileOperations.confirmDelete(entries, permanently: permanently) else { return }
            let next = panel.fileList.cursorAfterRemoving(Set(entries.map(\.resource)))
            do {
                try await LocalFileActions.delete(entries.compactMap(\.resource.localURL), permanently: permanently)
            } catch {
                services.notify(error.localizedDescription)
            }
            panel.refreshActiveTab(select: next)
            other.refreshActiveTab()
        }
    }

    /// F7: new folder in the active panel's folder; the cursor lands on it.
    private func createDirectory() {
        let panel = activePanel, other = inactivePanel
        guard let location = panel.activeTab.location, let directory = location.localURL else { return }
        runOperation { [self] in
            guard let name = await fileOperations.askFolderName(in: location.name.isEmpty ? location.path : location.name) else { return }
            do {
                let created = try await offMainThread { try LocalFileActions.createDirectory(named: name, in: directory) }
                panel.refreshActiveTab(select: ResourceRef(location.provider, VirtualPath.join(location.path, created.lastPathComponent)))
                other.refreshActiveTab()
            } catch {
                services.notify(error.localizedDescription)
            }
        }
    }

    // MARK: - Archives

    /// An archive the app can open (zip, 7z, ...), on disk or inside another archive.
    private func isArchive(_ entry: ListingEntry) -> Bool {
        services.registry.isContainer(entry.item, in: entry.resource.provider)
    }

    /// Opt+F5: packs the marked items (or the cursor's) into a new archive, by default in the
    /// active panel's folder and named after the item or its folder.
    private func compress() {
        let panel = activePanel, other = inactivePanel
        let entries = panel.fileList.targetEntries
        let urls = entries.compactMap(\.resource.localURL)
        let formats = services.registry.archiveWriters
        guard let format = formats.first, let firstURL = urls.first else { return }
        let folder = terminalFolder ?? firstURL.deletingLastPathComponent()
        let name = ArchiveCompression.fileName(ArchiveCompression.suggestedBaseName(for: urls), format: format)
        let suggested = folder.appending(path: name).path(percentEncoded: false)
        runOperation { [self] in
            guard let answer = await fileOperations.askCompress(sources: entries, suggestedPath: suggested, formats: formats) else { return }
            var select: ResourceRef?
            do {
                let destination = try await offMainThread { try ArchiveCompression.resolveDestination(typed: answer.path, format: answer.format) }
                let compression = ArchiveCompression(sources: entries.map(\.resource), destination: destination, format: answer.format)
                try compression.validate()
                let result = try await fileOperations.run(compression)
                panel.fileList.unmark(result.completed)
                if result.cancelled {
                    services.notify("Compress cancelled")
                } else if result.skipped > 0 {
                    services.notify("\(result.skipped) item\(result.skipped == 1 ? "" : "s") skipped")
                }
                if !result.cancelled, FileManager.default.fileExists(atPath: destination.path(percentEncoded: false)),
                   let location = panel.activeTab.location,
                   location.localURL.map(LocalFileSystemProvider.path(of:)) == LocalFileSystemProvider.path(of: destination.deletingLastPathComponent()) {
                    select = ResourceRef(location.provider, VirtualPath.join(location.path, destination.lastPathComponent))
                }
            } catch {
                services.notify(error.localizedDescription)
            }
            panel.refreshActiveTab(select: select)
            other.refreshActiveTab()
        }
    }

    /// Destinations the Extract dialog offers: next to the archives (when they're on disk, in
    /// one folder) and the other panel's folder (when it's on disk).
    private func extractChoices(for archives: [ListingEntry]) -> [(title: String, path: String)] {
        var choices: [(title: String, path: String)] = []
        let parents = Set(archives.map { $0.resource.localURL.map { LocalFileSystemProvider.path(of: $0.deletingLastPathComponent()) } })
        if parents.count == 1, let parent = parents.first ?? nil {
            choices.append(("Next to the archive", parent))
        }
        if let other = inactivePanel.activeTab.location, other.provider is LocalFileSystemProvider,
           let url = other.localURL, !choices.contains(where: { $0.path == LocalFileSystemProvider.path(of: url) }) {
            choices.append(("The other panel's folder", LocalFileSystemProvider.path(of: url)))
        }
        return choices
    }

    /// Opt+F9: extracts each marked archive (or the cursor's) into the chosen folder, through the
    /// same copy that copying out of an archive uses.
    private func extract() {
        let panel = activePanel, other = inactivePanel
        let archives = panel.fileList.targetEntries
        let choices = extractChoices(for: archives)
        let registry = services.registry
        runOperation { [self] in
            guard let typed = await fileOperations.askExtract(archives: archives, choices: choices) else { return }
            var skipped = 0
            var extracted: [ResourceRef] = []
            var landed: [String] = []
            var selections: [ObjectIdentifier: ResourceRef] = [:]
            do {
                let base = try await offMainThread { try ArchiveExtraction.resolveBase(typed: typed) }
                for archive in archives {
                    guard let root = try await services.retryingWithPassword(for: archive.item.name, { password in
                        try await registry.enterTarget(for: archive.item, in: archive.resource.provider, password: password)
                    }) ?? nil else {
                        services.notify("Extract cancelled")
                        break
                    }
                    let items = try await root.provider.list(root.path)
                    guard !items.isEmpty else {
                        services.notify("“\(archive.item.name)” is empty")
                        continue
                    }
                    let target = ArchiveExtraction.target(forArchiveNamed: archive.item.name, topLevelCount: items.count, in: base)
                    let transfer = FileTransfer(kind: .copy, sources: items.map { ResourceRef(root.provider, $0.path) }, target: target)
                    try transfer.validate()
                    let result = try await fileOperations.run(transfer, verb: "Extract")
                    skipped += result.skipped
                    if result.skipped == 0, !result.cancelled { extracted.append(archive.resource) }
                    landed.append(items.count == 1 ? items[0].name : target.directory.lastPathComponent)
                    if result.cancelled {
                        services.notify("Extract cancelled")
                        break
                    }
                }
                panel.fileList.unmark(extracted)
                if skipped > 0 { services.notify("\(skipped) item\(skipped == 1 ? "" : "s") skipped") }
                // The cursor goes to what was extracted, in whichever panel shows the folder.
                for showing in [panel, other] {
                    guard let location = showing.activeTab.location, let first = landed.first,
                          location.localURL.map(LocalFileSystemProvider.path(of:)) == LocalFileSystemProvider.path(of: base) else { continue }
                    selections[ObjectIdentifier(showing)] = ResourceRef(location.provider, VirtualPath.join(location.path, first))
                }
            } catch {
                services.notify(error.localizedDescription)
            }
            panel.refreshActiveTab(select: selections[ObjectIdentifier(panel)])
            other.refreshActiveTab(select: selections[ObjectIdentifier(other)])
        }
    }

    // MARK: - Find

    /// The active folder; in an expansion, the folder of the row under the cursor.
    private var findRoot: ResourceRef? {
        activePanel.activeTab.location ?? activePanel.fileList.currentEntry?.container
    }

    /// A new tab in the active panel showing a local `folder`, the cursor on `select`.
    func openTab(folder: URL, select: URL?) {
        let local = services.registry.local
        let panel = activePanel
        panel.openTab(location: local.ref(folder), select: select.map(local.ref))
        window?.makeKeyAndOrderFront(nil)
        panel.fileList.focus()
    }

    /// A chosen Find result: a new tab in its folder with the cursor on it.
    private func locate(_ entry: ListingEntry) {
        let panel = activePanel
        panel.openTab(location: entry.container, select: entry.resource)
        panel.fileList.focus()
    }

    // MARK: - Terminal

    /// The active panel's folder; in an expansion, the folder of the row under the cursor.
    /// Archives have no folder on disk to open a shell in.
    private var terminalFolder: URL? {
        let panel = activePanel
        if let location = panel.activeTab.location { return location.localURL }
        return panel.fileList.currentEntry?.container.localURL
    }

    /// Cmd+G: a new terminal window in `folder`. Handing a folder to a terminal app opens a shell
    /// there (Terminal, iTerm, Ghostty, ... all do this).
    private func openTerminal(in folder: URL) {
        let setting = services.terminalApp
        guard let app = Self.terminalApplication(setting) else {
            services.notify("Terminal app \"\(setting ?? "Terminal")\" was not found")
            return
        }
        Task {
            do {
                _ = try await NSWorkspace.shared.open([folder], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
            } catch {
                services.notify("Cannot open \(app.deletingPathExtension().lastPathComponent): \(error.localizedDescription)")
            }
        }
    }

    /// `terminal:` as a path, a bundle identifier or an app name; nil setting = Terminal.
    static func terminalApplication(_ setting: String?) -> URL? {
        let workspace = NSWorkspace.shared
        guard let setting, !setting.isEmpty else {
            return workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        }
        let expanded = (setting as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return FileManager.default.fileExists(atPath: expanded) ? URL(filePath: expanded) : nil
        }
        if let byID = workspace.urlForApplication(withBundleIdentifier: setting) { return byID }
        let name = setting.hasSuffix(".app") ? setting : setting + ".app"
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications/Utilities", "/System/Applications",
                       NSHomeDirectory() + "/Applications"]
        return folders.lazy.map { URL(filePath: $0).appending(path: name) }
            .first { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    // MARK: - Toolbar

    private static let toolbarCommands: [Command] = [
        .goBackInHistory, .goForwardInHistory, .goBackToParentFolder,
        .copy, .move, .rename, .delete, .createDirectory,
        .openFind, .openBatchRename,
        .expandCurrentFolder, .toggleViewMode, .toggleHiddenFiles, .refresh,
    ]

    /// A toggle's icon shows its current state: hidden files shown (eye) or not (eye.slash),
    /// tree view (indented list) or list view.
    static func symbol(for command: Command, checked: Bool = false) -> String {
        switch command {
        case .goBackInHistory: "chevron.left"
        case .goForwardInHistory: "chevron.right"
        case .goBackToParentFolder: "arrow.up"
        case .copy: "doc.on.doc"
        case .move: "arrow.right.doc.on.clipboard"
        case .rename: "pencil"
        case .delete: "trash"
        case .deletePermanently: "trash.slash"
        case .createDirectory: "folder.badge.plus"
        case .openFind: "magnifyingglass"
        case .openBatchRename: "character.cursor.ibeam"
        // Branch view: every subfolder's files stacked into one list.
        case .expandCurrentFolder: "square.3.layers.3d.down.right"
        case .toggleViewMode: checked ? "list.bullet.indent" : "list.triangle"
        case .toggleHiddenFiles: checked ? "eye" : "eye.slash"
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
        item.image = NSImage(systemSymbolName: Self.symbol(for: command, checked: services.router.isChecked(command)),
                             accessibilityDescription: command.title)
        item.target = services.router
        item.action = #selector(CommandRouter.performCommand(_:))
        item.isBordered = true
        return item
    }
}

/// The window's content: the warning bar (when there's something to fix) and the quick-access bar
/// across the top, the two panels below them, and the notice banner overlay.
@MainActor
final class MainContentViewController: NSViewController {
    let banner = NoticeBanner()
    let warningBar = WarningBar()
    let quickAccessBar = QuickAccessBar()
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
        warningBar.translatesAutoresizingMaskIntoConstraints = false
        quickAccessBar.translatesAutoresizingMaskIntoConstraints = false
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(warningBar)
        root.addSubview(quickAccessBar)
        root.addSubview(separator)
        root.addSubview(split.view)
        root.addSubview(banner)
        NSLayoutConstraint.activate([
            warningBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            warningBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            warningBar.topAnchor.constraint(equalTo: root.topAnchor),
            quickAccessBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            quickAccessBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            quickAccessBar.topAnchor.constraint(equalTo: warningBar.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            separator.topAnchor.constraint(equalTo: quickAccessBar.bottomAnchor),
            split.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            split.view.topAnchor.constraint(equalTo: separator.bottomAnchor),
            split.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            banner.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            banner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            banner.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -28),
        ])
        view = root
    }
}
