import CoreGraphics
import Foundation

public enum ViewMode: Sendable {
    case list
    case tree
}

/// What a tab needs from the app: providers, a place for notices, and a password prompt.
@MainActor
public protocol TabServices: AnyObject {
    var registry: ProviderRegistry { get }
    /// Recent Folders, shared by every tab.
    var recentFolders: RecentFolders { get }
    /// Shows a non-blocking message.
    var notify: (String) -> Void { get }
    /// Runs `attempt`, asking for a password whenever it reports one is needed or wrong. Nil
    /// when the user cancels the prompt.
    func retryingWithPassword<T>(for name: String, _ attempt: (String?) async throws -> T) async throws -> T?
}

/// All state of one tab. Tabs never own views: the panel shows the active tab through one
/// shared file list, which saves its view state (cursor, scroll, expanded nodes) back here
/// when the user switches away.
@MainActor
public final class TabModel {
    public enum Change: Sendable {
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

    public let id = UUID()
    private let services: any TabServices

    public private(set) var listing: any ListingSource
    public private(set) var entries: [ListingEntry] = []
    public private(set) var isLoading = false
    public private(set) var history = NavigationHistory()
    private var loadTask: Task<Void, Never>?
    private var navigationGeneration = 0

    public var showHidden = false { didSet { rebuildDisplayed(); notify(.displayOptionsChanged) } }
    public var viewMode: ViewMode = .list {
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
    public var sortOrder: FileSortOrder {
        get { isExpanded ? expandedSortOrder : directorySortOrder }
        set {
            guard newValue != sortOrder else { return }
            if isExpanded { expandedSortOrder = newValue } else { directorySortOrder = newValue }
            rebuildDisplayed()
            notify(.displayOptionsChanged)
        }
    }

    /// The quick filter as typed. Never survives a new folder or a tab switch.
    public private(set) var filterText = ""
    /// The filter in effect: `filterText` compiled, or the last valid one while `filterText`
    /// is an unfinished regular expression (then `filterError` says why).
    public private(set) var filter: NameFilter?
    public private(set) var filterError: String?
    public var hasFilter: Bool { !filterText.isEmpty }
    /// Entries in display order, hidden files and the quick filter applied.
    public private(set) var visibleEntries: [ListingEntry] = []
    /// How many rows there would be without the quick filter (its "12 of 340").
    public private(set) var unfilteredCount = 0
    /// Totals over `visibleEntries`, kept incrementally for the status bar (expansions reach
    /// hundreds of thousands of rows).
    public private(set) var summary = EntrySummary()

    // View state, owned by the file list.
    public var cursor: ResourceRef?
    public var marks: Set<ResourceRef> = []
    /// Folder totals calculated with Space, shown in the size column until the listing is
    /// reloaded (the contents may have changed by then).
    public private(set) var folderSizes: [ResourceRef: Int64] = [:]
    private var folderSizeTasks: [ResourceRef: Task<Void, Never>] = [:]
    public var scrollPosition: CGPoint?
    public var expandedNodes: Set<ResourceRef> = []
    /// Item to put the cursor on once the listing loads ("back" selects the folder we came from).
    public var pendingSelection: ResourceRef?
    /// Tree mode: listed children per expanded folder (unfiltered, unsorted), kept while the
    /// listing stays so collapsing/re-expanding or re-sorting doesn't hit the disk again.
    private var treeChildren: [ResourceRef: [FileItem]] = [:]
    /// The directory an expansion was started from: history "back" returns there.
    private var expansionOrigin: String?

    /// What a saved session reopens: the folder, or for an expansion the folder it started from.
    public var restorableAddress: String {
        location?.externalAddress ?? expansionOrigin ?? services.registry.homeDirectory.externalAddress
    }

    public var onChange: ((TabModel, Change) -> Void)?

    public init(services: any TabServices, location: ResourceRef) {
        self.services = services
        self.listing = DirectoryListing(location)
    }

    public var title: String { listing.title }
    public var address: String { listing.address }
    public var isExpanded: Bool { listing.kind == .expanded }
    public var location: ResourceRef? { listing.location }

    // MARK: - Navigation

    public enum HistoryMode: Sendable {
        /// A fresh navigation: pushes the previous location onto the back stack.
        case visit
        /// Back/forward/history jumps: the history struct already moved.
        case none
    }

    /// Lists a directory. The tab only switches once the listing succeeded, so an unreadable
    /// folder leaves the tab where it was (with a notice) instead of showing an empty list.
    public func navigate(to location: ResourceRef, select: ResourceRef? = nil, history mode: HistoryMode = .visit) async {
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
    public func navigate(toAddress address: String, history mode: HistoryMode = .visit) async -> Bool {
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
    public func expand(roots: [ResourceRef]) {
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
                    let unfiltered = self.withoutHidden(batch)
                    self.unfilteredCount += unfiltered.count
                    let shown = self.passingFilter(unfiltered)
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
    @discardableResult
    public func cancelLoading() -> Bool {
        guard isLoading else { return false }
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        notify(.loadingFinished)
        return true
    }

    /// Re-reads the listing; `select` puts the cursor on another row (after a rename or delete).
    public func refresh(select: ResourceRef? = nil) async {
        if let location = listing.location {
            await navigate(to: location, select: select ?? cursor, history: .none)
        } else if let expanded = listing as? ExpandedListing {
            expand(roots: expanded.roots)
        }
    }

    /// "Go up": parent folder, archive's containing folder, or the current row's container in
    /// an expansion.
    public func goBack(from current: ListingEntry?) async {
        guard let back = listing.backNavigation(from: current) else { return }
        await navigate(to: back.target, select: back.select)
    }

    public func goBackInHistory() async {
        // An expansion isn't a history entry: "back" just returns to where it started.
        if isExpanded, let expansionOrigin {
            await navigate(toAddress: expansionOrigin, history: .none)
            return
        }
        guard let target = history.goBack(from: address) else { return }
        await navigate(toAddress: target, history: .none)
    }

    public func goForwardInHistory() async {
        guard let target = history.goForward(from: address) else { return }
        await navigate(toAddress: target, history: .none)
    }

    public var canGoBackInHistory: Bool { !history.back.isEmpty || (isExpanded && expansionOrigin != nil) }
    public var canGoForwardInHistory: Bool { !history.forward.isEmpty }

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
            if mode == .visit {
                history.visit(newListing.address, from: previous.kind == .directory ? previous.address : nil)
            }
            services.recentFolders.remember(newListing.address)
        }
        if newListing.kind == .expanded, viewMode != .list {
            viewMode = .list
        }
        rebuildDisplayed()
        notify(.listingChanged)
    }

    // MARK: - Folder sizes

    public func isCalculatingSize(of folder: ResourceRef) -> Bool { folderSizeTasks[folder] != nil }

    /// Space on a folder: adds up everything inside it, like `du`, in the background.
    public func calculateSize(of folder: ResourceRef) {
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
    public func setFilter(_ text: String, mode: NameFilter.Mode) {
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

    public func clearFilter() { setFilter("", mode: .terms) }

    /// Whether the quick filter keeps `entry`: its name matches. In tree mode an open folder
    /// also stays when something inside it stays, so matches deeper down keep their path.
    private func passes(_ entry: ListingEntry, _ filter: NameFilter) -> Bool {
        if filter.matches(entry.item.name) { return true }
        let folder = entry.resource
        guard viewMode == .tree, entry.item.kind == .directory, expandedNodes.contains(folder),
              let children = treeChildren[folder] else { return false }
        return children.contains { child in
            (showHidden || !child.isHidden)
                && passes(ListingEntry(item: child, provider: folder.provider, container: folder), filter)
        }
    }

    private func withoutHidden(_ entries: [ListingEntry]) -> [ListingEntry] {
        showHidden ? entries : entries.filter { !$0.item.isHidden }
    }

    private func passingFilter(_ entries: [ListingEntry]) -> [ListingEntry] {
        filter.map { filter in entries.filter { passes($0, filter) } } ?? entries
    }

    private func rebuildDisplayed() {
        let unfiltered = withoutHidden(entries)
        unfilteredCount = unfiltered.count
        visibleEntries = FileSorter.sort(passingFilter(unfiltered), by: sortOrder)
        summary = EntrySummary()
        summary.add(visibleEntries)
    }

    // MARK: - Tree mode

    /// The listed children of an opened folder, if already read for this listing.
    public func cachedChildren(of folder: ResourceRef) -> [FileItem]? { treeChildren[folder] }

    /// Reads an opened folder's children once per listing (collapsing, re-opening and re-sorting
    /// reuse them).
    public func children(of folder: ResourceRef) async throws -> [FileItem] {
        if let cached = treeChildren[folder] { return cached }
        let generation = navigationGeneration
        let items = try await folder.provider.list(folder.path)
        if generation == navigationGeneration { treeChildren[folder] = items }
        return items
    }

    /// An opened folder's rows: hidden files and the quick filter applied, in display order.
    public func displayedChildren(of folder: ResourceRef, items: [FileItem]) -> [ListingEntry] {
        let entries = items.map { ListingEntry(item: $0, provider: folder.provider, container: folder) }
        return FileSorter.sort(passingFilter(withoutHidden(entries)), by: sortOrder)
    }

    private func notify(_ change: Change) {
        onChange?(self, change)
    }
}

/// File/folder counts and total file size of a set of rows.
public struct EntrySummary: Sendable, Equatable {
    public var files = 0
    public var folders = 0
    public var bytes: Int64 = 0

    public init() {}

    public mutating func add(_ entries: some Sequence<ListingEntry>) {
        for entry in entries { add(entry.item) }
    }

    public mutating func add(_ item: FileItem) {
        if item.isDirectoryLike {
            folders += 1
        } else {
            files += 1
            bytes += item.size ?? 0
        }
    }
}
