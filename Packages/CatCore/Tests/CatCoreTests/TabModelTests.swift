import Foundation
import Testing
@testable import CatCore

@MainActor
private final class StubServices: TabServices {
    let registry = ProviderRegistry()
    let recentFolders = RecentFolders()
    var notices: [String] = []
    var notify: (String) -> Void { { [weak self] in self?.notices.append($0) } }

    func retryingWithPassword<T>(for name: String, _ attempt: (String?) async throws -> T) async throws -> T? {
        try await attempt(nil)
    }
}

@MainActor
struct TabModelTests {
    private static func memoryTree() -> MemoryProvider {
        MemoryProvider(tree: [
            "/": [MemoryProvider.dir("/docs"), MemoryProvider.file("/readme.txt"),
                  FileItem(name: ".secret", path: "/.secret", kind: .file)],
            "/docs": [MemoryProvider.file("/docs/guide.md"), MemoryProvider.file("/docs/notes.txt")],
            "/locked": [],
        ])
    }

    @Test func historyGoesBackAndForward() async throws {
        let tree = try TempTree()
        try tree.directory("a")
        try tree.directory("b")
        let tab = TabModel(services: StubServices(), location: tree.ref())
        await tab.navigate(to: tree.ref("a"))
        await tab.navigate(to: tree.ref("b"))
        #expect(tab.address == tree.path("b"))
        await tab.goBackInHistory()
        #expect(tab.address == tree.path("a"))
        #expect(tab.canGoForwardInHistory)
        await tab.goForwardInHistory()
        #expect(tab.address == tree.path("b"))
    }

    @Test func everyTabSharesOneRecentFoldersList() async throws {
        let tree = try TempTree()
        try tree.directory("a")
        try tree.directory("b")
        let services = StubServices()
        let left = TabModel(services: services, location: tree.ref())
        let right = TabModel(services: services, location: tree.ref())
        await left.navigate(to: tree.ref("a"))
        await right.navigate(to: tree.ref("b"))
        #expect(services.recentFolders.addresses == [tree.path("b"), tree.path("a")])
        // Revisiting a listed folder, from any tab and by Back too, moves it to the top.
        await left.navigate(to: tree.ref("b"))
        #expect(services.recentFolders.addresses == [tree.path("b"), tree.path("a")])
        await left.goBackInHistory()
        #expect(services.recentFolders.addresses == [tree.path("a"), tree.path("b")])
    }

    @Test func anUnreadableFolderLeavesTheTabWhereItWas() async {
        let provider = Self.memoryTree()
        provider.failing = ["/locked"]
        let services = StubServices()
        let tab = TabModel(services: services, location: ResourceRef(provider, "/"))
        await tab.navigate(to: ResourceRef(provider, "/"))
        await tab.navigate(to: ResourceRef(provider, "/locked"))
        #expect(tab.location?.path == "/")
        #expect(tab.entries.count == 3)
        #expect(services.notices.count == 1)
    }

    @Test func hiddenFilesAndFilterCounts() async {
        let provider = Self.memoryTree()
        let tab = TabModel(services: StubServices(), location: ResourceRef(provider, "/"))
        await tab.navigate(to: ResourceRef(provider, "/"))
        #expect(tab.visibleEntries.map(\.item.name) == ["docs", "readme.txt"])
        tab.showHidden = true
        #expect(tab.visibleEntries.count == 3)
        tab.setFilter("read", mode: .terms)
        #expect(tab.visibleEntries.map(\.item.name) == ["readme.txt"])
        #expect(tab.unfilteredCount == 3)
    }

    @Test func refreshKeepsMarksButAnotherFolderClearsThem() async {
        let provider = Self.memoryTree()
        let tab = TabModel(services: StubServices(), location: ResourceRef(provider, "/"))
        await tab.navigate(to: ResourceRef(provider, "/"))
        let readme = ResourceRef(provider, "/readme.txt")
        tab.marks = [readme]
        await tab.refresh()
        #expect(tab.marks == [readme])
        await tab.navigate(to: ResourceRef(provider, "/docs"))
        #expect(tab.marks.isEmpty)
    }

    @Test func treeFilterKeepsAnOpenFolderThatHoldsAMatch() async throws {
        let provider = Self.memoryTree()
        let tab = TabModel(services: StubServices(), location: ResourceRef(provider, "/"))
        await tab.navigate(to: ResourceRef(provider, "/"))
        tab.viewMode = .tree
        let docs = ResourceRef(provider, "/docs")
        tab.expandedNodes.insert(docs)
        let children = try await tab.children(of: docs)
        #expect(tab.cachedChildren(of: docs)?.count == 2)
        tab.setFilter("guide", mode: .terms)
        #expect(tab.visibleEntries.map(\.item.name) == ["docs"])
        #expect(tab.displayedChildren(of: docs, items: children).map(\.item.name) == ["guide.md"])
        // A new listing forgets what tree mode read.
        await tab.navigate(to: docs)
        #expect(tab.cachedChildren(of: docs) == nil)
    }

    @Test func anExpansionStreamsInAndKeepsItsOwnSortOrder() async throws {
        let provider = Self.memoryTree()
        let tab = TabModel(services: StubServices(), location: ResourceRef(provider, "/"))
        await tab.navigate(to: ResourceRef(provider, "/"))
        tab.sortOrder = FileSortOrder(key: .size, ascending: false)
        tab.expand(roots: [ResourceRef(provider, "/")])
        #expect(tab.isExpanded)
        for _ in 0..<1000 where tab.isLoading { await Task.yield() }
        #expect(!tab.isLoading)
        #expect(Set(tab.visibleEntries.map(\.item.name)) == ["readme.txt", "guide.md", "notes.txt"])
        #expect(tab.sortOrder == FileSortOrder())
        // (History "back" reopens the origin by address, which only local folders have.)
        await tab.navigate(to: ResourceRef(provider, "/"))
        #expect(tab.sortOrder == FileSortOrder(key: .size, ascending: false))
    }
}
