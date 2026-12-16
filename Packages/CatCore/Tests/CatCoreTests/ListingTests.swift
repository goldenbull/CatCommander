import Foundation
import Testing
@testable import CatCore

struct DirectoryListingTests {
    @Test func backGoesToParentSelectingCurrentDirectory() throws {
        let tree = try TempTree()
        let listing = DirectoryListing(tree.ref("a/b"))
        let back = listing.backNavigation(from: nil)
        #expect(back?.target == tree.ref("a"))
        #expect(back?.select == tree.ref("a/b"))
    }

    @Test func rootHasNoBackTargetOnLocalDisk() {
        let listing = DirectoryListing(ResourceRef(LocalFileSystemProvider.shared, "/"))
        #expect(listing.backNavigation(from: nil) == nil)
        #expect(listing.title == "/")
    }

    @Test func yieldsAllEntriesIncludingHidden() async throws {
        let tree = try TempTree()
        try tree.file("a")
        try tree.file(".b")
        let entries = try await DirectoryListing(tree.ref()).entries(includeHidden: false).collect()
        #expect(Set(entries.map(\.item.name)) == ["a", ".b"])
        #expect(entries.allSatisfy { $0.container == tree.ref() })
    }
}

struct ExpandedListingTests {
    private func sampleProvider() -> MemoryProvider {
        MemoryProvider(tree: [
            "/root": [MemoryProvider.file("/root/z.txt"), MemoryProvider.dir("/root/b"), MemoryProvider.dir("/root/a"),
                      FileItem(name: ".git", path: "/root/.git", kind: .directory)],
            "/root/a": [MemoryProvider.file("/root/a/1.txt"), MemoryProvider.dir("/root/a/deep")],
            "/root/a/deep": [MemoryProvider.file("/root/a/deep/x")],
            "/root/b": [MemoryProvider.file("/root/b/2.txt")],
            "/root/.git": [MemoryProvider.file("/root/.git/HEAD")],
        ])
    }

    @Test func filesOnlyDepthFirstWithRelativeDirectories() async throws {
        let provider = sampleProvider()
        let listing = ExpandedListing(roots: [ResourceRef(provider, "/root")], batchSize: 2)
        let entries = try await listing.entries(includeHidden: false).collect()

        #expect(entries.map(\.item.path) == [
            "/root/z.txt",
            "/root/a/1.txt",
            "/root/a/deep/x",
            "/root/b/2.txt",
        ])
        #expect(entries.first { $0.item.name == "x" }?.relativeDirectory == "a/deep")
        #expect(entries.first { $0.item.name == "z.txt" }?.relativeDirectory == "")
    }

    @Test func hiddenEntriesAndTheirSubtreesAreOptional() async throws {
        let provider = sampleProvider()
        let listing = ExpandedListing(roots: [ResourceRef(provider, "/root")])
        let withHidden = try await listing.entries(includeHidden: true).collect()
        #expect(withHidden.contains { $0.item.path == "/root/.git/HEAD" })
    }

    @Test func unreadableSubdirectoryIsSkippedButRootFailureThrows() async throws {
        let provider = sampleProvider()
        provider.failing = ["/root/a"]
        let entries = try await ExpandedListing(roots: [ResourceRef(provider, "/root")]).entries(includeHidden: false).collect()
        #expect(entries.contains { $0.item.path == "/root/b/2.txt" })
        #expect(!entries.contains { $0.item.path == "/root/a/1.txt" })

        provider.failing = ["/root"]
        await #expect(throws: FileSystemError.accessDenied("/root")) {
            _ = try await ExpandedListing(roots: [ResourceRef(provider, "/root")]).entries(includeHidden: false).collect()
        }
    }

    @Test func multipleRootsQualifyRelativeDirectoryWithRootName() async throws {
        let provider = sampleProvider()
        let listing = ExpandedListing(roots: [ResourceRef(provider, "/root/a"), ResourceRef(provider, "/root/b")])
        let entries = try await listing.entries(includeHidden: false).collect()
        #expect(entries.first { $0.item.name == "x" }?.relativeDirectory == "a/deep")
        #expect(entries.first { $0.item.name == "2.txt" }?.relativeDirectory == "b")
    }

    @Test func backOpensTheRowsOwnContainer() async throws {
        let provider = sampleProvider()
        let listing = ExpandedListing(roots: [ResourceRef(provider, "/root")])
        let entries = try await listing.entries(includeHidden: false).collect()
        let deep = try #require(entries.first { $0.item.name == "x" })
        let back = listing.backNavigation(from: deep)
        #expect(back?.target == ResourceRef(provider, "/root/a/deep"))
        #expect(back?.select == deep.resource)
    }

    @Test func cancellationStopsTheScan() async throws {
        let tree = try TempTree()
        for i in 0..<50 { try tree.file("d\(i)/f") }
        let listing = ExpandedListing(roots: [tree.ref()], batchSize: 1)
        var received = 0
        for try await batch in listing.entries(includeHidden: false) {
            received += batch.count
            if received >= 3 { break }
        }
        #expect(received < 100)
    }
}

struct FileSorterTests {
    private func entry(_ item: FileItem, relative: String = "") -> ListingEntry {
        let provider = MemoryProvider(tree: [:])
        return ListingEntry(item: item, provider: provider, container: ResourceRef(provider, "/"), relativeDirectory: relative)
    }

    @Test func foldersFirstThenNaturalNameOrder() {
        let entries = [
            entry(MemoryProvider.file("/file10")), entry(MemoryProvider.dir("/zdir")),
            entry(MemoryProvider.file("/file2")), entry(MemoryProvider.dir("/adir")),
        ]
        let sorted = FileSorter.sort(entries, by: FileSortOrder())
        #expect(sorted.map(\.item.name) == ["adir", "zdir", "file2", "file10"])

        let descending = FileSorter.sort(entries, by: FileSortOrder(key: .name, ascending: false))
        #expect(descending.map(\.item.name) == ["zdir", "adir", "file10", "file2"])
    }

    @Test func sizeSortKeepsFoldersByName() {
        let entries = [
            entry(MemoryProvider.file("/big", size: 100)), entry(MemoryProvider.file("/small", size: 1)),
            entry(MemoryProvider.dir("/b")), entry(MemoryProvider.dir("/a")),
        ]
        let sorted = FileSorter.sort(entries, by: FileSortOrder(key: .size, ascending: false))
        #expect(sorted.map(\.item.name) == ["b", "a", "big", "small"])
    }
}

struct NavigationHistoryTests {
    @Test func backAndForward() {
        var history = NavigationHistory()
        history.visit("/b", from: "/a")
        history.visit("/c", from: "/b")
        #expect(history.goBack(from: "/c") == "/b")
        #expect(history.goBack(from: "/b") == "/a")
        #expect(history.goBack(from: "/a") == nil)
        #expect(history.goForward(from: "/a") == "/b")

        history.visit("/d", from: "/b")
        #expect(history.forward.isEmpty)
    }

    @MainActor @Test func recentFoldersAreUniqueAndBounded() {
        let recent = RecentFolders()
        for i in 0..<60 { recent.remember("/\(i)") }
        recent.remember("/30")
        #expect(recent.addresses.count == RecentFolders.maxCount)
        #expect(recent.addresses.first == "/30")
        #expect(recent.addresses.filter { $0 == "/30" }.count == 1)
    }

    @MainActor @Test func recentFoldersReportChangesAndCleanASavedList() {
        let recent = RecentFolders(addresses: ["/a", "/b", "/a"] + (0..<60).map { "/\($0)" })
        #expect(recent.addresses.prefix(3) == ["/a", "/b", "/0"])
        #expect(recent.addresses.count == RecentFolders.maxCount)
        var saved: [[String]] = []
        recent.onChange = { saved.append($0) }
        recent.remember("/a")
        #expect(saved.isEmpty)
        recent.remember("/b")
        #expect(saved.count == 1)
        #expect(saved.last?.prefix(2) == ["/b", "/a"])
    }
}

@Suite struct FileSorterMergeTests {
    @Test func mergeMatchesFullSort() {
        let provider = MemoryProvider(tree: [:])
        let container = ResourceRef(provider, "/")
        func entry(_ item: FileItem) -> ListingEntry { ListingEntry(item: item, provider: provider, container: container) }
        let first = ["b.txt", "file10", "file2"].map { entry(MemoryProvider.file("/" + $0)) } + [entry(MemoryProvider.dir("/zeta"))]
        let second = ["a.txt", "file3"].map { entry(MemoryProvider.file("/" + $0)) } + [entry(MemoryProvider.dir("/alpha"))]
        for order in [FileSortOrder(), FileSortOrder(key: .name, ascending: false), FileSortOrder(key: .ext)] {
            let merged = FileSorter.merge(FileSorter.sort(first, by: order), with: second, by: order)
            #expect(merged.map { $0.item.name } == FileSorter.sort(first + second, by: order).map { $0.item.name })
        }
    }
}
