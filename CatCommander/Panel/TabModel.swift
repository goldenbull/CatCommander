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
    var viewMode: ViewMode = .list { didSet { if oldValue != viewMode { notify(.displayOptionsChanged) } } }

    /// Directories and expansions keep separate orders: an expansion reads best grouped by path.
    private var directorySortOrder = FileSortOrder()
    private var expandedSortOrder = FileSortOrder(key: .path)
    var sortOrder: FileSortOrder {
        get { isExpanded ? expandedSortOrder : directorySortOrder }
        set {
            guard newValue != sortOrder else { return }
            if isExpanded { expandedSortOrder = newValue } else { directorySortOrder = newValue }
            rebuildDisplayed()
            notify(.displayOptionsChanged)
        }
    }

    /// Entries in display order, hidden files filtered as configured.
    private(set) var visibleEntries: [ListingEntry] = []

    // View state, owned by the file list.
    var cursor: ResourceRef?
    var marks: Set<ResourceRef> = []
    var scrollPosition: NSPoint?
    var expandedNodes: Set<ResourceRef> = []
    /// Item to put the cursor on once the listing loads ("back" selects the folder we came from).
    var pendingSelection: ResourceRef?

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
            let resolved = try await services.registry.resolve(address: address)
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
        commit(target, entries: [], select: nil, history: .none)
        isLoading = true
        loadTask = Task { [weak self] in
            do {
                for try await batch in target.entries(includeHidden: true) {
                    guard let self, generation == self.navigationGeneration else { return }
                    self.entries.append(contentsOf: batch)
                    let shown = self.showHidden ? batch : batch.filter { !$0.item.isHidden }
                    self.visibleEntries = FileSorter.merge(self.visibleEntries, with: shown, by: self.sortOrder)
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

    func refresh() async {
        if let location = listing.location {
            await navigate(to: location, select: cursor, history: .none)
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
        guard let target = history.goBack(from: address) else { return }
        await navigate(toAddress: target, history: .none)
    }

    func goForwardInHistory() async {
        guard let target = history.goForward(from: address) else { return }
        await navigate(toAddress: target, history: .none)
    }

    var canGoBackInHistory: Bool { !history.back.isEmpty }
    var canGoForwardInHistory: Bool { !history.forward.isEmpty }

    private func commit(_ newListing: any ListingSource, entries newEntries: [ListingEntry], select: ResourceRef?, history mode: HistoryMode) {
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        let previous = listing
        listing = newListing
        entries = newEntries
        // Marks never survive a listing change (TC convention); view state starts fresh.
        marks = []
        cursor = nil
        scrollPosition = nil
        expandedNodes = []
        pendingSelection = select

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

    private func rebuildDisplayed() {
        visibleEntries = FileSorter.sort(showHidden ? entries : entries.filter { !$0.item.isHidden }, by: sortOrder)
    }

    private func notify(_ change: Change) {
        onChange?(self, change)
    }
}
