import AppKit
import CatCore

@MainActor
protocol FileListDelegate: AnyObject {
    func fileListOpenInNewTab(_ location: ResourceRef)
    /// Marks or cursor changed: refresh the status bar.
    func fileListStateDidChange()
    /// Files changed on disk through this list (rename): other views of the folder refresh.
    func fileListDidModifyFiles()
    /// A character was typed in browsing mode: start the quick filter with it.
    func fileListDidStartTyping(_ event: NSEvent)
}

/// Shows the active tab of one panel. One instance per panel, shared by all of its tabs:
/// switching tabs saves this view's state (cursor, scroll) into the old TabModel and restores
/// the new one's.
///
/// The cursor is the outline view's (single) selected row; marks are a separate set in the tab
/// and draw as red text, as in Total Commander.
@MainActor
final class FileListViewController: NSViewController, CommandHandler, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate, NSTextFieldDelegate {
    weak var delegate: FileListDelegate?
    private let services: AppServices
    private let side: PanelSide
    let outlineView = FileOutlineView()
    private let scrollView = NSScrollView()
    private var nodes: [FileNode] = []
    /// Every node built so far (top level and tree children), for O(1) cursor lookups.
    private var nodeMap: [ResourceRef: FileNode] = [:]
    private var appendRefreshPending = false
    /// Grows when refreshing a huge streamed list gets slow, so the UI never falls behind.
    private var appendRefreshInterval: TimeInterval = 0.4
    /// Set while the view itself pushes the tab's sort order into the header, so the header's
    /// change callback doesn't echo it back.
    private var applyingSortDescriptors = false

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    init(services: AppServices, side: PanelSide) {
        self.services = services
        self.side = side
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var tab: TabModel? {
        willSet { saveViewState() }
        didSet { reload() }
    }

    // MARK: - View

    override func loadView() {
        for column in FileColumn.allCases {
            let tableColumn = NSTableColumn(identifier: column.identifier)
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.minWidth = 30
            if let key = column.sortKey {
                tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: key.rawValue, ascending: key == .name || key == .ext || key == .path)
            }
            if column == .size { tableColumn.headerCell.alignment = .right }
            outlineView.addTableColumn(tableColumn)
        }
        outlineView.outlineTableColumn = outlineView.tableColumn(withIdentifier: FileColumn.name.identifier)
        outlineView.indentationPerLevel = 0
        outlineView.style = .fullWidth
        outlineView.rowSizeStyle = .custom
        outlineView.rowHeight = 20
        outlineView.intercellSpacing = NSSize(width: 6, height: 0)
        outlineView.usesAlternatingRowBackgroundColors = true
        outlineView.allowsMultipleSelection = false
        outlineView.allowsEmptySelection = true
        outlineView.allowsColumnReordering = true
        outlineView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outlineView.autosaveName = "FileList.\(side == .left ? "left" : "right")"
        outlineView.autosaveTableColumns = true
        // The full timestamp needs its width; a narrower one saved earlier would cut it off.
        if let modified = outlineView.tableColumn(withIdentifier: FileColumn.modified.identifier) {
            modified.minWidth = FileColumn.modified.width
            modified.width = max(modified.width, FileColumn.modified.width)
        }
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.doubleAction = #selector(doubleClicked)
        // Typing filters the list instead (see FileOutlineView.keyDown).
        outlineView.allowsTypeSelect = false
        outlineView.onTyping = { [weak self] event in self?.delegate?.fileListDidStartTyping(event) }

        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu

        scrollView.documentView = outlineView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        view = scrollView
        reload()
    }

    func focus() {
        view.window?.makeFirstResponder(outlineView)
    }

    private var didFitColumns = false

    override func viewDidLayout() {
        super.viewDidLayout()
        if !didFitColumns, scrollView.contentView.bounds.width > 0 {
            didFitColumns = true
            fitNameColumn()
        }
    }

    /// Name is the flexible column: it takes whatever the fixed-width columns leave. In an
    /// expansion it shares that space with Path.
    private func fitNameColumn() {
        guard let name = outlineView.tableColumn(withIdentifier: FileColumn.name.identifier),
              let path = outlineView.tableColumn(withIdentifier: FileColumn.path.identifier) else { return }
        let fixed = outlineView.tableColumns.filter { !$0.isHidden && $0 !== name && $0 !== path }
        let visibleCount = fixed.count + (path.isHidden ? 1 : 2)
        let available = scrollView.contentView.bounds.width - fixed.reduce(0) { $0 + $1.width }
            - outlineView.intercellSpacing.width * CGFloat(visibleCount) - 2
        if path.isHidden {
            name.width = max(name.minWidth, available)
        } else {
            name.width = max(120, available * 0.55)
            path.width = max(path.minWidth, available - name.width)
        }
    }

    // MARK: - Tab state

    func tabDidChange(_ change: TabModel.Change) {
        guard isViewLoaded, let tab else { return }
        switch change {
        case .listingChanged:
            reload()
        case .entriesAppended:
            // Batches arrive every 100 ms; redrawing a list of 100k rows that often would starve
            // the main thread, so coalesce.
            if !appendRefreshPending {
                appendRefreshPending = true
                DispatchQueue.main.asyncAfter(deadline: .now() + appendRefreshInterval) { [weak self] in
                    MainActor.assumeIsolated { self?.applyAppendedEntries() }
                }
            }
            return
        case .displayOptionsChanged, .filterChanged:
            let cursor = currentEntry?.resource ?? tab.cursor
            updateColumns()
            rebuildNodes()
            outlineView.reloadData()
            restoreExpansion(of: nodes)
            select(resource: cursor, scroll: true)
            if outlineView.selectedRow < 0 { selectRow(0, scroll: true) }
        case .loadingFinished:
            applyAppendedEntries()
        case .folderSizesChanged:
            reloadVisibleRows()
        }
        delegate?.fileListStateDidChange()
    }

    /// Shows rows added by a streaming expansion, keeping the cursor on the same item without
    /// scrolling: the user may be browsing the first results while the scan continues.
    private func applyAppendedEntries() {
        guard appendRefreshPending else { return }
        appendRefreshPending = false
        guard tab?.isExpanded == true else { return }
        let started = Date()
        let cursor = currentEntry?.resource
        rebuildNodes(reusing: true)
        outlineView.reloadData()
        select(resource: cursor, scroll: false)
        if outlineView.selectedRow < 0 { selectRow(0, scroll: false) }
        delegate?.fileListStateDidChange()
        appendRefreshInterval = max(0.4, Date().timeIntervalSince(started) * 5)
    }

    private func saveViewState() {
        guard isViewLoaded, let tab else { return }
        tab.cursor = currentEntry?.resource
        tab.scrollPosition = scrollView.contentView.bounds.origin
    }

    /// Fills the view from the tab: a fresh listing puts the cursor on its pending selection
    /// (e.g. the folder we came up from); a tab switch restores the saved cursor and scroll.
    private func reload() {
        guard isViewLoaded, let tab else { return }
        // Read the saved state first: reloading fires selection callbacks that update the cursor.
        let pending = tab.pendingSelection, savedCursor = tab.cursor, savedScroll = tab.scrollPosition
        tab.pendingSelection = nil
        updateColumns()
        rebuildNodes()
        outlineView.deselectAll(nil)
        outlineView.reloadData()
        restoreExpansion(of: nodes)

        if let pending {
            select(resource: pending, scroll: true)
            if outlineView.selectedRow < 0 { selectRow(0, scroll: true) }
        } else if let scroll = savedScroll {
            select(resource: savedCursor, scroll: false)
            if outlineView.selectedRow < 0 { selectRow(0, scroll: false) }
            scrollView.contentView.scroll(to: scroll)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        } else {
            select(resource: savedCursor, scroll: true)
            if outlineView.selectedRow < 0 { selectRow(0, scroll: true) }
        }
    }

    /// `reusing` keeps existing node objects (streamed appends); otherwise nodes start fresh so
    /// tree children are rebuilt with the current sort and hidden-file settings.
    private func rebuildNodes(reusing: Bool = false) {
        if !reusing {
            appendRefreshPending = false
            appendRefreshInterval = 0.4
        }
        markedRows = nil
        let previous = reusing ? nodeMap : [:]
        let entries = tab?.visibleEntries ?? []
        nodeMap = Dictionary(minimumCapacity: entries.count)
        nodes = entries.map { entry in
            let node = previous[entry.resource] ?? FileNode(entry: entry)
            nodeMap[entry.resource] = node
            return node
        }
    }

    private func updateColumns() {
        guard let tab else { return }
        // List mode is the same outline with nothing expandable and no indentation.
        let indentation: CGFloat = tab.viewMode == .tree && !tab.isExpanded ? 14 : 0
        if outlineView.indentationPerLevel != indentation {
            outlineView.indentationPerLevel = indentation
        }
        if let path = outlineView.tableColumn(withIdentifier: FileColumn.path.identifier), path.isHidden == tab.isExpanded {
            path.isHidden = !tab.isExpanded
            if didFitColumns { fitNameColumn() }
        }
        let order = tab.sortOrder
        let descriptor = NSSortDescriptor(key: order.key.rawValue, ascending: order.ascending)
        if outlineView.sortDescriptors.first != descriptor {
            applyingSortDescriptors = true
            outlineView.sortDescriptors = [descriptor]
            applyingSortDescriptors = false
        }
    }

    // MARK: - Cursor

    var currentNode: FileNode? {
        let row = outlineView.selectedRow
        return row >= 0 ? outlineView.item(atRow: row) as? FileNode : nil
    }

    var currentEntry: ListingEntry? { currentNode?.entry }

    private func selectRow(_ row: Int, scroll: Bool) {
        guard outlineView.numberOfRows > 0 else { return }
        let clamped = min(max(row, 0), outlineView.numberOfRows - 1)
        outlineView.selectRowIndexes(IndexSet(integer: clamped), byExtendingSelection: false)
        if scroll { outlineView.scrollRowToVisible(clamped) }
    }

    private func select(resource: ResourceRef?, scroll: Bool) {
        guard let resource else { return }
        let row = row(for: resource)
        if row >= 0 { selectRow(row, scroll: scroll) }
    }

    private func row(for resource: ResourceRef) -> Int {
        guard let node = nodeMap[resource] else { return -1 }
        return outlineView.row(forItem: node)
    }

    /// Moves the cursor while the quick filter field has the keyboard (Up/Down, Page Up/Down).
    func moveCursor(by rows: Int) {
        let current = outlineView.selectedRow
        selectRow(current < 0 ? 0 : current + rows, scroll: true)
    }

    func moveCursorByPage(_ direction: Int) { moveCursor(by: direction * rowsPerPage) }

    private var rowsPerPage: Int {
        max(1, Int(scrollView.contentView.bounds.height / (outlineView.rowHeight + outlineView.intercellSpacing.height)) - 1)
    }

    /// Marked entries, or the cursor's entry when nothing is marked (TC's rule for operations).
    /// Get Info's items: the marked rows or the cursor row, or the listed folder itself when
    /// the list is empty. Only items on disk (not inside archives).
    private var infoTargets: [URL] {
        let entries = targetEntries
        if !entries.isEmpty { return entries.compactMap { $0.resource.localURL } }
        return tab?.location?.localURL.map { [$0] } ?? []
    }

    var targetEntries: [ListingEntry] {
        guard let tab else { return [] }
        // Rows the quick filter hides keep their marks but are never acted on.
        if !tab.marks.isEmpty {
            let marked = markedRows ?? rowNodes.map(\.entry).filter { tab.marks.contains($0.resource) }
            markedRows = marked
            if !marked.isEmpty { return marked }
        }
        return currentEntry.map { [$0] } ?? []
    }

    /// The marked rows in display order, worked out once per change of marks or rows: menus and
    /// the toolbar ask after every event, and an expansion can have 100k rows.
    private var markedRows: [ListingEntry]?

    /// Where the cursor goes when `removed` disappear: the next remaining row, else the one before.
    func cursorAfterRemoving(_ removed: Set<ResourceRef>) -> ResourceRef? {
        let rows = rowNodes.map(\.entry.resource)
        let start = max(outlineView.selectedRow, 0)
        guard start < rows.count else { return nil }
        return rows[start...].first { !removed.contains($0) } ?? rows[..<start].last { !removed.contains($0) }
    }

    /// Every displayed file row, top level and opened tree nodes alike.
    private var rowNodes: [FileNode] {
        (0..<outlineView.numberOfRows).compactMap { outlineView.item(atRow: $0) as? FileNode }
    }

    // MARK: - Marks

    /// Totals over the marked rows, for the status bar.
    var markedSummary: EntrySummary {
        var summary = EntrySummary()
        for resource in tab?.marks ?? [] {
            if let node = nodeMap[resource] { summary.add(node.entry.item) }
        }
        return summary
    }

    private func setMarked(_ marked: Bool, _ resources: some Sequence<ResourceRef>) {
        guard let tab else { return }
        for resource in resources {
            if marked { tab.marks.insert(resource) } else { tab.marks.remove(resource) }
        }
        marksDidChange()
    }

    /// Call after changing `tab.marks`: redraws the rows and updates the status bar.
    private func marksDidChange() {
        markedRows = nil
        reloadVisibleRows()
        delegate?.fileListStateDidChange()
    }

    private func reloadVisibleRows() {
        let visible = outlineView.rows(in: outlineView.visibleRect)
        outlineView.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<(visible.location + visible.length)),
                               columnIndexes: IndexSet(integersIn: 0..<outlineView.numberOfColumns))
    }

    func unmark(_ resources: [ResourceRef]) {
        setMarked(false, resources)
    }

    /// `calculatingFolderSize`: Space (Mark / Unmark) on a folder also shows how much it
    /// holds, as in TC; Insert and Shift+arrows only mark.
    private func toggleMarkAtCursor(calculatingFolderSize: Bool = false) {
        guard let tab, let entry = currentEntry else { return }
        if calculatingFolderSize, entry.item.kind == .directory || entry.item.kind == .package,
           tab.folderSizes[entry.resource] == nil {
            tab.calculateSize(of: entry.resource)
        }
        setMarked(!tab.marks.contains(entry.resource), [entry.resource])
    }

    // MARK: - Opening

    @objc private func doubleClicked() {
        guard outlineView.clickedRow >= 0 else { return }
        _ = perform(.goIntoCurrentFolder)
    }

    /// Enter: folders are entered, containers (zip/7z) too; files and packages open with their
    /// default app (decision F). Right steps in only: on a file or package it does nothing.
    private func open(_ entry: ListingEntry, openFiles: Bool = true) {
        let item = entry.item
        if item.isDirectoryLike {
            navigate(to: entry.resource)
        } else if item.kind != .package, services.registry.isContainer(item, in: entry.resource.provider) {
            enter(entry)
        } else if openFiles {
            openWithDefaultApp(entry)
        }
    }

    /// Cmd+PageDown: look inside packages and containers.
    private func enter(_ entry: ListingEntry) {
        Task {
            do {
                let registry = services.registry
                guard let result = try await services.retryingWithPassword(for: entry.item.name, { password in
                    try await registry.enterTarget(for: entry.item, in: entry.resource.provider, password: password)
                }) else { return }
                if let target = result {
                    await tab?.navigate(to: target)
                } else {
                    services.notify("\(entry.item.name) cannot be opened as a folder")
                }
            } catch {
                services.notify("Cannot open \(entry.item.name): \(error.localizedDescription)")
            }
        }
    }

    private func navigate(to location: ResourceRef) {
        Task { await tab?.navigate(to: location) }
    }

    /// Enter on a file, Shift+Enter and F4: the app macOS assigns to the file type.
    private func openWithDefaultApp(_ entry: ListingEntry) {
        withLocalFile(entry) { NSWorkspace.shared.open($0) }
    }

    /// F3: the file in the system Preview app. Types Preview doesn't open are reported instead of
    /// launching Preview just to show its error.
    private func openInPreview(_ entry: ListingEntry) {
        withLocalFile(entry) { [services] url in
            let workspace = NSWorkspace.shared
            guard let preview = workspace.urlForApplication(withBundleIdentifier: "com.apple.Preview") else {
                services.notify("The Preview app was not found")
                return
            }
            let previewPath = preview.resolvingSymlinksInPath().path
            guard workspace.urlsForApplications(toOpen: url).contains(where: { $0.resolvingSymlinksInPath().path == previewPath }) else {
                services.notify("Preview cannot open \(url.lastPathComponent)")
                return
            }
            Task {
                do {
                    _ = try await workspace.open([url], withApplicationAt: preview, configuration: NSWorkspace.OpenConfiguration())
                } catch {
                    services.notify("Cannot open \(url.lastPathComponent) in Preview: \(error.localizedDescription)")
                }
            }
        }
    }

    /// Runs `body` with a local file for `entry`: the file itself, or for archive entries a
    /// temporary copy (encrypted ones ask for the password).
    private func withLocalFile(_ entry: ListingEntry, _ body: @escaping @MainActor (URL) -> Void) {
        if let url = entry.resource.localURL {
            body(url)
        } else if let provider = entry.resource.provider as? any ExtractingProvider {
            Task {
                do {
                    guard let file = try await services.retryingWithPassword(for: entry.item.name, { password in
                        if let password, let archive = provider as? ArchiveFileSystemProvider { archive.currentPassword = password }
                        return try await provider.extractToTemporaryFile(entry.item.path)
                    }) else { return }
                    body(file)
                } catch {
                    services.notify("Cannot extract \(entry.item.name): \(error.localizedDescription)")
                }
            }
        } else {
            services.notify("\(entry.item.name) has no local file to open")
        }
    }

    private func canEnter(_ entry: ListingEntry) -> Bool {
        entry.item.isDirectoryLike || entry.item.kind == .package
            || services.registry.isContainer(entry.item, in: entry.resource.provider)
    }

    private func copyToPasteboard(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
    }

    // MARK: - CommandHandler

    func canPerform(_ command: Command) -> Bool {
        guard let tab else { return false }
        let entry = currentEntry
        switch command {
        case .goIntoCurrentFolder, .openWithDefaultApp, .stepIntoFolder:
            return entry != nil
        case .stepOutOfFolder:
            if tab.viewMode == .tree, let node = currentNode,
               outlineView.isItemExpanded(node) || outlineView.parent(forItem: node) != nil { return true }
            return tab.listing.backNavigation(from: entry) != nil
        case .previewFile, .editFile:
            // Files and packages; folders have nothing to show or edit.
            return entry.map { !$0.item.isDirectoryLike } ?? false
        case .rename:
            return renaming == nil && entry?.resource.localURL != nil && entry?.resource.provider is LocalFileSystemProvider
        case .copyItemNames, .copyItemPaths:
            return !targetEntries.isEmpty
        case .enterItem:
            return entry.map(canEnter) ?? false
        case .revealInFinder:
            return targetEntries.contains { $0.resource.localURL != nil }
        case .showInfo:
            return !infoTargets.isEmpty
        case .goBackToParentFolder:
            return tab.listing.backNavigation(from: entry) != nil
        case .gotoFirstItem, .gotoLastItem, .pageUp, .pageDown, .toggleMark, .selectAndMoveUp, .selectAndMoveDown,
             .selectAll, .reverseSelection:
            return !nodes.isEmpty
        case .clearSelection:
            return tab.isLoading || tab.hasFilter || !tab.marks.isEmpty
        case .openSelectedFolderInNewTab:
            return entry?.item.isDirectoryLike == true || tab.location != nil
        case .copyContainerPath:
            return true
        case .expandCurrentFolder:
            return expandCurrentFolderRoot != nil
        case .expandSelectedFolders:
            return targetEntries.contains { $0.item.kind == .directory }
        default:
            return false
        }
    }

    func perform(_ command: Command) -> Bool {
        guard canPerform(command), let tab else { return false }
        let current = outlineView.selectedRow
        switch command {
        case .goIntoCurrentFolder:
            if let entry = currentEntry { open(entry) }
        case .stepIntoFolder:
            if tab.viewMode == .tree, let node = currentNode {
                expandOrStepIn(node)
            } else if let entry = currentEntry {
                open(entry, openFiles: false)
            }
        case .stepOutOfFolder:
            if tab.viewMode == .tree, let node = currentNode, collapseOrStepOut(node) { break }
            goToParentFolder()
        case .expandCurrentFolder:
            if let root = expandCurrentFolderRoot { tab.expand(roots: [root]) }
        case .expandSelectedFolders:
            tab.expand(roots: targetEntries.filter { $0.item.kind == .directory }.map(\.resource))
        case .enterItem:
            if let entry = currentEntry { enter(entry) }
        case .openWithDefaultApp, .editFile:
            if let entry = currentEntry { openWithDefaultApp(entry) }
        case .previewFile:
            if let entry = currentEntry { openInPreview(entry) }
        case .rename:
            beginRename()
        case .revealInFinder:
            NSWorkspace.shared.activateFileViewerSelecting(targetEntries.compactMap { $0.resource.localURL })
        case .showInfo:
            if let message = FinderInfo.show(infoTargets) { services.notify(message) }
        case .goBackToParentFolder:
            goToParentFolder()
        case .gotoFirstItem: selectRow(0, scroll: true)
        case .gotoLastItem: selectRow(outlineView.numberOfRows - 1, scroll: true)
        case .pageUp: selectRow(current - rowsPerPage, scroll: true)
        case .pageDown: selectRow(current + rowsPerPage, scroll: true)
        case .toggleMark:
            toggleMarkAtCursor(calculatingFolderSize: true)
        case .selectAndMoveDown:
            toggleMarkAtCursor()
            selectRow(current + 1, scroll: true)
        case .selectAndMoveUp:
            toggleMarkAtCursor()
            selectRow(current - 1, scroll: true)
        case .selectAll:
            setMarked(true, rowNodes.map(\.entry.resource))
        case .reverseSelection:
            tab.marks = Set(rowNodes.map(\.entry.resource)).subtracting(tab.marks)
            marksDidChange()
        case .clearSelection:
            // Esc first stops a running expansion scan, then clears the quick filter, then marks.
            guard !tab.cancelLoading() else { break }
            if tab.hasFilter {
                tab.clearFilter()
            } else {
                setMarked(false, tab.marks)
            }
        case .openSelectedFolderInNewTab:
            if let entry = currentEntry, entry.item.isDirectoryLike {
                delegate?.fileListOpenInNewTab(entry.resource)
            } else if let location = tab.location {
                delegate?.fileListOpenInNewTab(location)
            }
        case .copyContainerPath:
            let path = tab.isExpanded ? currentEntry?.container.externalAddress : nil
            copyToPasteboard([path ?? tab.address])
        case .copyItemNames:
            copyToPasteboard(targetEntries.map(\.item.name))
        case .copyItemPaths:
            copyToPasteboard(targetEntries.map(\.resource.externalAddress))
        default:
            return false
        }
        return true
    }

    // MARK: - Tree mode

    /// From a nested tree row, "up" means the listed folder's parent, as from the top level.
    private func goToParentFolder() {
        guard let tab else { return }
        let entry = currentNode.flatMap { outlineView.level(forItem: $0) == 0 ? $0.entry : nil }
        Task { await tab.goBack(from: entry) }
    }

    /// Cmd+B: the folder under the cursor; on a file, the folder the panel shows.
    private var expandCurrentFolderRoot: ResourceRef? {
        if let entry = currentEntry, entry.item.kind == .directory { return entry.resource }
        return tab?.location
    }

    private func expandOrStepIn(_ node: FileNode) {
        guard node.canHaveChildren else {
            if let entry = currentEntry { open(entry, openFiles: false) }
            return
        }
        if outlineView.isItemExpanded(node) {
            if let first = node.children?.first { selectRow(outlineView.row(forItem: first), scroll: true) }
        } else {
            outlineView.expandItem(node)
        }
    }

    /// Collapses an open node or moves to the parent row; false at the top level (the caller
    /// then goes to the parent folder).
    private func collapseOrStepOut(_ node: FileNode) -> Bool {
        if outlineView.isItemExpanded(node) {
            outlineView.collapseItem(node)
            return true
        }
        if let parent = outlineView.parent(forItem: node) {
            selectRow(outlineView.row(forItem: parent), scroll: true)
            return true
        }
        return false
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? FileNode, let tab else { return }
        tab.expandedNodes.insert(node.entry.resource)
        guard node.children == nil, !node.isLoading else { return }
        if let cached = tab.cachedChildren(of: node.entry.resource) {
            node.children = childNodes(of: node, items: cached)
            return
        }
        node.isLoading = true
        let resource = node.entry.resource
        Task { [weak self, weak node, weak tab] in
            let result: Result<[FileItem], Error>
            do {
                guard let tab else { return }
                result = .success(try await tab.children(of: resource))
            } catch { result = .failure(error) }
            guard let self, let node, let tab = self.tab else { return }
            node.isLoading = false
            switch result {
            case .success(let items):
                node.children = self.childNodes(of: node, items: items)
            case .failure(let error):
                node.children = []
                tab.expandedNodes.remove(resource)
                self.services.notify("Cannot open \(resource.externalAddress): \(error.localizedDescription)")
            }
            // The node may have been replaced by a rebuild meanwhile; then there's nothing to show.
            guard self.outlineView.row(forItem: node) >= 0 else { return }
            let cursor = self.currentEntry?.resource
            self.markedRows = nil
            self.outlineView.reloadItem(node, reloadChildren: true)
            self.restoreExpansion(of: node.children ?? [])
            self.select(resource: cursor, scroll: false)
        }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        markedRows = nil
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        markedRows = nil
        guard let node = notification.userInfo?["NSObject"] as? FileNode, !isRestoringExpansion else { return }
        tab?.expandedNodes.remove(node.entry.resource)
    }

    private func childNodes(of node: FileNode, items: [FileItem]) -> [FileNode] {
        guard let tab else { return [] }
        return tab.displayedChildren(of: node.entry.resource, items: items).map { entry in
            let child = FileNode(entry: entry)
            nodeMap[entry.resource] = child
            return child
        }
    }

    private var isRestoringExpansion = false

    /// Re-opens the tab's expanded folders after a rebuild (sort, hidden toggle, tab switch).
    private func restoreExpansion(of candidates: [FileNode]) {
        guard let tab, tab.viewMode == .tree, !tab.isExpanded, !tab.expandedNodes.isEmpty else { return }
        isRestoringExpansion = true
        defer { isRestoringExpansion = false }
        for node in candidates where tab.expandedNodes.contains(node.entry.resource) {
            outlineView.expandItem(node)
            if let children = node.children { restoreExpansion(of: children) }
        }
    }

    // MARK: - Context menu

    private static let contextCommands: [Command] = [.goIntoCurrentFolder, .enterItem, .openWithDefaultApp, .revealInFinder, .showInfo, .copyItemPaths]

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard currentEntry != nil else { return }
        func add(_ command: Command, title: String? = nil) {
            menu.addItem(MenuBuilder.commandItem(command, title: title, keymap: services.keymap, router: services.router))
        }
        for command in Self.contextCommands {
            add(command, title: command == .copyItemPaths ? "Copy Path" : nil)
            if command == .openWithDefaultApp { menu.addItem(.separator()) }
        }
        // Archive commands; the menu validates whether they can run right now.
        menu.addItem(.separator())
        add(.compress)
        let entries = targetEntries
        if !entries.isEmpty, entries.allSatisfy({ services.registry.isContainer($0.item, in: $0.resource.provider) }) {
            add(.extractArchive)
        }
    }

    // MARK: - Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? FileNode else { return item == nil ? nodes.count : 0 }
        return node.children?.count ?? (node.isLoading ? 1 : 0)
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? FileNode else { return nodes[index] }
        return node.children?[index] ?? node.placeholder
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        tab?.viewMode == .tree && tab?.isExpanded == false && (item as? FileNode)?.canHaveChildren == true
    }

    func outlineView(_ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !applyingSortDescriptors, let tab, let descriptor = outlineView.sortDescriptors.first,
              let key = descriptor.key.flatMap(SortKey.init(rawValue:)) else { return }
        tab.sortOrder = FileSortOrder(key: key, ascending: descriptor.ascending)
    }

    // MARK: - Delegate

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let tableColumn, let column = FileColumn(rawValue: tableColumn.identifier.rawValue) else { return nil }
        let cell = outlineView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? FileCellView
            ?? FileCellView(identifier: tableColumn.identifier, showsIcon: column == .name,
                            alignment: column == .size ? .right : .left,
                            monospacedDigits: column == .size || column == .modified)

        guard let node = item as? FileNode else {
            cell.configure(text: column == .name ? "Loading…" : "", image: nil, marked: false, hidden: true)
            return cell
        }
        let entry = node.entry
        let item = entry.item
        let marked = tab?.marks.contains(entry.resource) == true
        switch column {
        case .name:
            let text = item.isDirectoryLike ? item.name : item.baseName
            let icon = IconCache.shared.icon(for: entry) { [weak self, weak node] in
                if let node { self?.reloadIcon(for: node) }
            }
            cell.configure(text: text, image: icon, marked: marked, hidden: item.isHidden,
                           tooltip: item.linkTarget.map { "\(item.name) → \($0)" })
        case .ext:
            cell.configure(text: item.isDirectoryLike ? "" : item.fileExtension, image: nil, marked: marked, hidden: item.isHidden)
        case .size:
            cell.configure(text: sizeText(entry), image: nil, marked: marked, hidden: item.isHidden)
        case .modified:
            cell.configure(text: item.modified.map(Self.dateFormatter.string(from:)) ?? "", image: nil, marked: marked, hidden: item.isHidden)
        case .permissions:
            cell.configure(text: item.permissionsDescription, image: nil, marked: marked, hidden: item.isHidden)
        case .path:
            cell.configure(text: entry.relativeDirectory, image: nil, marked: marked, hidden: item.isHidden)
        }
        return cell
    }

    private func sizeText(_ entry: ListingEntry) -> String {
        let item = entry.item
        if let total = tab?.folderSizes[entry.resource] { return ByteSize.string(total) }
        if tab?.isCalculatingSize(of: entry.resource) == true { return "…" }
        if item.isDirectoryLike { return item.kind == .symlink ? "<LNK>" : "<DIR>" }
        guard let size = item.size, item.kind != .package else { return "" }
        return ByteSize.string(size)
    }

    // MARK: - Inline rename

    private var renaming: (entry: ListingEntry, cell: FileCellView)?

    /// Shift+F6 / F2: edit the name in place, the base name selected (like Finder). Enter
    /// renames, Esc cancels, clicking elsewhere renames.
    private func beginRename() {
        let row = outlineView.selectedRow
        guard let entry = currentEntry, row >= 0,
              let column = outlineView.tableColumns.firstIndex(where: { $0.identifier == FileColumn.name.identifier }) else { return }
        outlineView.scrollRowToVisible(row)
        guard let cell = outlineView.view(atColumn: column, row: row, makeIfNecessary: true) as? FileCellView,
              let field = cell.textField else { return }
        renaming = (entry, cell)
        cell.beginEditing(name: entry.item.name, delegate: self)
        view.window?.makeFirstResponder(field)
        let name = entry.item.name as NSString
        let ext = entry.item.fileExtension
        let baseLength = ext.isEmpty ? name.length : name.length - (ext as NSString).length - 1
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: baseLength)
    }

    private func finishRename(commit: Bool) {
        guard let (entry, cell) = renaming else { return }
        renaming = nil
        let newName = cell.textField?.stringValue ?? entry.item.name
        cell.endEditing()
        view.window?.makeFirstResponder(outlineView)
        let row = outlineView.row(for: cell)
        if row >= 0 {
            outlineView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integersIn: 0..<outlineView.numberOfColumns))
        }
        guard commit, newName != entry.item.name, let url = entry.resource.localURL,
              let parent = VirtualPath.parent(of: entry.resource.path), let tab else { return }
        Task {
            do {
                try await offMainThread { _ = try LocalFileActions.rename(url, to: newName) }
                let renamed = ResourceRef(entry.resource.provider, VirtualPath.join(parent, newName))
                if tab.marks.remove(entry.resource) != nil {
                    tab.marks.insert(renamed)
                    markedRows = nil
                }
                delegate?.fileListDidModifyFiles()
                await tab.refresh(select: renamed)
            } catch {
                services.notify(error.localizedDescription)
            }
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard renaming != nil else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            finishRename(commit: true)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            finishRename(commit: false)
            return true
        default:
            return false
        }
    }

    /// Focus left the field (a click elsewhere): keep the new name, as Finder does.
    func controlTextDidEndEditing(_ notification: Notification) {
        finishRename(commit: true)
    }

    private func reloadIcon(for node: FileNode) {
        let row = outlineView.row(forItem: node)
        guard row >= 0, let column = outlineView.tableColumns.firstIndex(where: { $0.identifier == FileColumn.name.identifier }) else { return }
        outlineView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: column))
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        guard tableColumn?.identifier == FileColumn.name.identifier else { return nil }
        return (item as? FileNode)?.entry.item.name
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        item is FileNode
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        tab?.cursor = currentEntry?.resource
    }
}
