import AppKit
import CatCore

enum ViewMode {
    case list
    case tree
}

/// All state of one tab. Tabs never own views: the panel shows the active tab through one
/// shared file list, which saves its view state (cursor, scroll, expanded nodes) back here
/// when the user switches away.
@MainActor
final class TabModel {
    enum Change {
        /// A new listing replaced the old one (entries reset).
        case listingChanged
        /// More entries arrived for the current listing (expansion scan).
        case entriesAppended
        case loadingFinished
        /// Hidden files, sort order or view mode changed; same entries.
        case displayOptionsChanged
        /// A folder size (Space) started or finished calculating.
        case folderSizesChanged
        /// The quick filter changed; same entries, fewer or more of them shown.
        case filterChanged
    }

    let id = UUID()
    private let services: AppServices

    private(set) var listing: any ListingSource
    private(set) var entries: [ListingEntry] = []
    private(set) var isLoading = false
    private(set) var history = NavigationHistory()
    private var loadTask: Task<Void, Never>?
    private var navigationGeneration = 0

    var showHidden = false { didSet { rebuildDisplayed(); notify(.displayOptionsChanged) } }
    var viewMode: ViewMode = .list {
        didSet {
            guard oldValue != viewMode else { return }
            // The filter keeps folders in tree mode only.
            if filter != nil { rebuildDisplayed() }
            notify(.displayOptionsChanged)
        }
    }

    /// Directories and expansions keep separate orders (both start by name; same-named files in
    /// an expansion then go by path), so re-sorting one doesn't change the other.
    private var directorySortOrder = FileSortOrder()
    private var expandedSortOrder = FileSortOrder()
    var sortOrder: FileSortOrder {
        get { isExpanded ? expandedSortOrder : directorySortOrder }
        set {
            guard newValue != sortOrder else { return }
            if isExpanded { expandedSortOrder = newValue } else { directorySortOrder = newValue }
            rebuildDisplayed()
            notify(.displayOptionsChanged)
        }
    }

    /// The quick filter as typed. Never survives a new folder or a tab switch.
    private(set) var filterText = ""
    /// The filter in effect: `filterText` compiled, or the last valid one while `filterText`
    /// is an unfinished regular expression (then `filterError` says why).
    private(set) var filter: NameFilter?
    private(set) var filterError: String?
    var hasFilter: Bool { !filterText.isEmpty }
    /// Entries in display order, hidden files and the quick filter applied.
    private(set) var visibleEntries: [ListingEntry] = []
    /// How many rows there would be without the quick filter (its "12 of 340").
    private(set) var unfilteredCount = 0
    /// Totals over `visibleEntries`, kept incrementally for the status bar (expansions reach
    /// hundreds of thousands of rows).
    private(set) var summary = EntrySummary()

    // View state, owned by the file list.
    var cursor: ResourceRef?
    var marks: Set<ResourceRef> = []
    /// Folder totals calculated with Space, shown in the size column until the listing is
    /// reloaded (the contents may have changed by then).
    private(set) var folderSizes: [ResourceRef: Int64] = [:]
    private var folderSizeTasks: [ResourceRef: Task<Void, Never>] = [:]
    var scrollPosition: NSPoint?
    var expandedNodes: Set<ResourceRef> = []
    /// Item to put the cursor on once the listing loads ("back" selects the folder we came from).
    var pendingSelection: ResourceRef?
    /// Tree mode: listed children per expanded folder (unfiltered, unsorted), kept while the
    /// listing stays so collapsing/re-expanding or re-sorting doesn't hit the disk again.
    var treeChildren: [ResourceRef: [FileItem]] = [:]
    /// The directory an expansion was started from: history "back" returns there.
    private var expansionOrigin: String?

    /// What a saved session reopens: the folder, or for an expansion the folder it started from.
    var restorableAddress: String {
        location?.externalAddress ?? expansionOrigin ?? services.registry.homeDirectory.externalAddress
    }

    var onChange: ((TabModel, Change) -> Void)?

    init(services: AppServices, location: ResourceRef) {
        self.services = services
        self.listing = DirectoryListing(location)
    }

    var title: String { listing.title }
    var address: String { listing.address }
    var isExpanded: Bool { listing.kind == .expanded }
    var location: ResourceRef? { listing.location }

    // MARK: - Navigation

    enum HistoryMode {
        /// A fresh navigation: pushes the previous location onto the back stack.
        case visit
        /// Back/forward/history jumps: the history struct already moved.
        case none
    }

    /// Lists a directory. The tab only switches once the listing succeeded, so an unreadable
    /// folder leaves the tab where it was (with a notice) instead of showing an empty list.
    func navigate(to location: ResourceRef, select: ResourceRef? = nil, history mode: HistoryMode = .visit) async {
        navigationGeneration += 1
        let generation = navigationGeneration
        let target = DirectoryListing(location)
        do {
            let loaded = try await target.entries(includeHidden: true).collect()
            guard generation == navigationGeneration else { return }
            commit(target, entries: loaded, select: select, history: mode)
        } catch {
            guard generation == navigationGeneration, !(error is CancellationError) else { return }
            services.notify("Cannot open \(location.externalAddress): \(error.localizedDescription)")
        }
    }

    /// Navigates to a typed or remembered address.
    @discardableResult
    func navigate(toAddress address: String, history mode: HistoryMode = .visit) async -> Bool {
        do {
            let registry = services.registry
            guard let resolved = try await services.retryingWithPassword(for: VirtualPath.lastComponent(address), { password in
                try await registry.resolve(address: address, password: password)
            }) else { return false }
            await navigate(to: resolved.location, select: resolved.select, history: mode)
            return true
        } catch {
            services.notify("Cannot open \(address): \(error.localizedDescription)")
            return false
        }
    }

    /// Starts TC's branch view over `roots`; entries stream in while the scan runs.
    func expand(roots: [ResourceRef]) {
        navigationGeneration += 1
        let generation = navigationGeneration
        let target = ExpandedListing(roots: roots)
        let origin = isExpanded ? expansionOrigin : address
        commit(target, entries: [], select: nil, history: .none)
        expansionOrigin = origin
        isLoading = true
        loadTask = Task { [weak self] in
            do {
                for try await batch in target.entries(includeHidden: true) {
                    guard let self, generation == self.navigationGeneration else { return }
                    self.entries.append(contentsOf: batch)
                    let unfiltered = self.showHidden ? batch : batch.filter { !$0.item.isHidden }
                    self.unfilteredCount += unfiltered.count
                    let shown = self.filter.map { filter in unfiltered.filter { self.passes($0, filter) } } ?? unfiltered
                    self.visibleEntries = FileSorter.merge(self.visibleEntries, with: shown, by: self.sortOrder)
                    self.summary.add(shown)
                    self.notify(.entriesAppended)
                }
            } catch {
                if let self, generation == self.navigationGeneration, !(error is CancellationError) {
                    self.services.notify("Expansion failed: \(error.localizedDescription)")
                }
            }
            guard let self, generation == self.navigationGeneration else { return }
            self.isLoading = false
            self.notify(.loadingFinished)
        }
    }

    /// Stops a running expansion scan, keeping what was found so far.
    func cancelLoading() -> Bool {
        guard isLoading else { return false }
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        notify(.loadingFinished)
        return true
    }

    /// Re-reads the listing; `select` puts the cursor on another row (after a rename or delete).
    func refresh(select: ResourceRef? = nil) async {
        if let location = listing.location {
            await navigate(to: location, select: select ?? cursor, history: .none)
        } else if let expanded = listing as? ExpandedListing {
            expand(roots: expanded.roots)
        }
    }

    /// "Go up": parent folder, archive's containing folder, or the current row's container in
    /// an expansion.
    func goBack(from current: ListingEntry?) async {
        guard let back = listing.backNavigation(from: current) else { return }
        await navigate(to: back.target, select: back.select)
    }

    func goBackInHistory() async {
        // An expansion isn't a history entry: "back" just returns to where it started.
        if isExpanded, let expansionOrigin {
            await navigate(toAddress: expansionOrigin, history: .none)
            return
        }
        guard let target = history.goBack(from: address) else { return }
        await navigate(toAddress: target, history: .none)
    }

    func goForwardInHistory() async {
        guard let target = history.goForward(from: address) else { return }
        await navigate(toAddress: target, history: .none)
    }

    var canGoBackInHistory: Bool { !history.back.isEmpty || (isExpanded && expansionOrigin != nil) }
    var canGoForwardInHistory: Bool { !history.forward.isEmpty }

    private func commit(_ newListing: any ListingSource, entries newEntries: [ListingEntry], select: ResourceRef?, history mode: HistoryMode) {
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        let previous = listing
        listing = newListing
        entries = newEntries
        expansionOrigin = nil
        treeChildren = [:]
        pendingSelection = select
        cancelFolderSizes()
        // Refreshing the same folder keeps marks and open tree nodes; anything else starts
        // fresh (marks never survive a directory change - TC convention).
        let isRefresh = previous.kind == newListing.kind && previous.address == newListing.address
        if !isRefresh {
            filterText = ""
            filter = nil
            filterError = nil
            marks = []
            cursor = nil
            scrollPosition = nil
            expandedNodes = []
        }

        if newListing.kind == .directory, newListing.location?.provider.tracksHistory == true {
            switch mode {
            case .visit:
                history.visit(newListing.address, from: previous.kind == .directory ? previous.address : nil)
            case .none:
                history.remember(newListing.address)
            }
        }
        if newListing.kind == .expanded, viewMode != .list {
            viewMode = .list
        }
        rebuildDisplayed()
        notify(.listingChanged)
    }

    // MARK: - Folder sizes

    func isCalculatingSize(of folder: ResourceRef) -> Bool { folderSizeTasks[folder] != nil }

    /// Space on a folder: adds up everything inside it, like `du`, in the background.
    func calculateSize(of folder: ResourceRef) {
        guard folderSizeTasks[folder] == nil else { return }
        folderSizeTasks[folder] = Task { [weak self] in
            let result: Int64?
            do {
                result = try await FolderSize.total(of: folder)
            } catch is CancellationError {
                return
            } catch {
                Log.fileSystem.notice("Folder size of \(folder.externalAddress, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                result = nil
            }
            guard let self, !Task.isCancelled else { return }
            folderSizeTasks[folder] = nil
            if let result { folderSizes[folder] = result }
            notify(.folderSizesChanged)
        }
        notify(.folderSizesChanged)
    }

    private func cancelFolderSizes() {
        folderSizeTasks.values.forEach { $0.cancel() }
        folderSizeTasks = [:]
        folderSizes = [:]
    }

    // MARK: - Quick filter

    /// Sets the quick filter from typed text; empty text removes it. A regular expression that
    /// doesn't compile (yet) keeps the previous filter and reports `filterError`.
    func setFilter(_ text: String, mode: NameFilter.Mode) {
        let new: NameFilter?
        let problem: String?
        do {
            new = try NameFilter(text, mode: mode)
            problem = nil
        } catch {
            new = filter
            problem = error.localizedDescription
        }
        guard text != filterText || new != filter || problem != filterError else { return }
        filterText = text
        filterError = problem
        if new != filter {
            filter = new
            rebuildDisplayed()
        }
        notify(.filterChanged)
    }

    func clearFilter() { setFilter("", mode: .terms) }

    /// Whether the quick filter keeps `entry`: its name matches. In tree mode an open folder
    /// also stays when something inside it stays, so matches deeper down keep their path.
    func passes(_ entry: ListingEntry, _ filter: NameFilter) -> Bool {
        if filter.matches(entry.item.name) { return true }
        let folder = entry.resource
        guard viewMode == .tree, entry.item.kind == .directory, expandedNodes.contains(folder),
              let children = treeChildren[folder] else { return false }
        return children.contains { child in
            (showHidden || !child.isHidden)
                && passes(ListingEntry(item: child, provider: folder.provider, container: folder), filter)
        }
    }

    private func rebuildDisplayed() {
        let unfiltered = showHidden ? entries : entries.filter { !$0.item.isHidden }
        unfilteredCount = unfiltered.count
        let shown = filter.map { filter in unfiltered.filter { passes($0, filter) } } ?? unfiltered
        visibleEntries = FileSorter.sort(shown, by: sortOrder)
        summary = EntrySummary()
        summary.add(visibleEntries)
    }

    private func notify(_ change: Change) {
        onChange?(self, change)
    }
}

/// File/folder counts and total file size of a set of rows.
struct EntrySummary {
    var files = 0
    var folders = 0
    var bytes: Int64 = 0

    mutating func add(_ entries: some Sequence<ListingEntry>) {
        for entry in entries { add(entry.item) }
    }

    mutating func add(_ item: FileItem) {
        if item.isDirectoryLike {
            folders += 1
        } else {
            files += 1
            bytes += item.size ?? 0
        }
    }
}
