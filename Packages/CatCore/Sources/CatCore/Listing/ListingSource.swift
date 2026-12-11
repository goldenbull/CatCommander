import Foundation

public enum ListingKind: Sendable, Hashable {
    /// One real container - a writable target when its provider allows it.
    case directory
    /// TC's branch view (Ctrl+B / Ctrl+Shift+B): a read-only projection of whole subtrees.
    case expanded
}

/// One row of a listing. Every row keeps its own resource and container, so projections may
/// mix providers and "go back" from any row knows where it came from.
public struct ListingEntry: Sendable, Hashable {
    public let item: FileItem
    public let resource: ResourceRef
    public let container: ResourceRef
    /// Directory of the item relative to the expansion root ("" in plain directory listings).
    public let relativeDirectory: String

    public init(item: FileItem, provider: any FileSystemProvider, container: ResourceRef, relativeDirectory: String = "") {
        self.item = item
        self.resource = ResourceRef(provider, item.path)
        self.container = container
        self.relativeDirectory = relativeDirectory
    }
}

/// Describes what one tab shows and how "go back up" behaves from it.
public protocol ListingSource: Sendable {
    var kind: ListingKind { get }
    /// The listed container; nil for projections.
    var location: ResourceRef? { get }
    /// Tab-label text.
    var title: String { get }
    /// Address-bar text.
    var address: String { get }
    /// Streams entries in batches. A directory listing yields once; an expansion yields as it
    /// scans. Cancelling the consuming task stops the scan.
    func entries(includeHidden: Bool) -> AsyncThrowingStream<[ListingEntry], Error>
    func backNavigation(from current: ListingEntry?) -> BackNavigation?
}

public struct DirectoryListing: ListingSource {
    public let location: ResourceRef?
    private let directory: ResourceRef

    public init(_ directory: ResourceRef) {
        self.directory = directory
        self.location = directory
    }

    public var kind: ListingKind { .directory }
    public var address: String { directory.externalAddress }

    public var title: String {
        if directory.path == VirtualPath.root {
            // Archive roots are named after the archive; the local root after the boot volume.
            return directory.provider.exitTarget?.select?.name ?? "/"
        }
        return directory.name
    }

    /// Hidden items are always included here: the UI filters them, so toggling is instant.
    public func entries(includeHidden: Bool) -> AsyncThrowingStream<[ListingEntry], Error> {
        let directory = directory
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let items = try await directory.provider.list(directory.path)
                    continuation.yield(items.map {
                        ListingEntry(item: $0, provider: directory.provider, container: directory)
                    })
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func backNavigation(from current: ListingEntry?) -> BackNavigation? {
        if let parent = directory.provider.parentPath(of: directory.path) {
            return BackNavigation(target: ResourceRef(directory.provider, parent), select: directory)
        }
        return directory.provider.exitTarget
    }
}

public struct ExpandedListing: ListingSource {
    public let roots: [ResourceRef]
    public let batchSize: Int

    public init(roots: [ResourceRef], batchSize: Int = 256) {
        precondition(!roots.isEmpty, "an expansion needs at least one root")
        self.roots = roots
        self.batchSize = batchSize
    }

    public var kind: ListingKind { .expanded }
    public var location: ResourceRef? { nil }
    public var title: String { roots.count == 1 ? "⤓ " + roots[0].name : "⤓ \(roots.count) folders" }
    public var address: String {
        "⤓ " + roots.map(\.externalAddress).joined(separator: ", ")
    }

    /// Files only (folders are walked, not listed), depth-first in name order. Packages count as
    /// files. Unreadable subdirectories are skipped (logged); only a failing root fails the
    /// whole stream. Symlinked directories are neither listed nor descended into, which also
    /// rules out cycles.
    public func entries(includeHidden: Bool) -> AsyncThrowingStream<[ListingEntry], Error> {
        let roots = roots
        let batchSize = batchSize
        let qualifyWithRootName = roots.count > 1
        return AsyncThrowingStream { continuation in
            let task = Task {
                var batch: [ListingEntry] = []
                var lastYield = ContinuousClock.now
                func flush(force: Bool) {
                    guard !batch.isEmpty else { return }
                    if force || batch.count >= batchSize || ContinuousClock.now - lastYield > .milliseconds(100) {
                        continuation.yield(batch)
                        batch.removeAll(keepingCapacity: true)
                        lastYield = .now
                    }
                }
                do {
                    for root in roots {
                        var pending: [ResourceRef] = [root]
                        while let directory = pending.popLast() {
                            try Task.checkCancellation()
                            let items: [FileItem]
                            do {
                                items = try await directory.provider.list(directory.path)
                            } catch {
                                if directory == root { throw error }
                                Log.fileSystem.notice("Expansion skipped \(directory.externalAddress, privacy: .public): \(error.localizedDescription, privacy: .public)")
                                continue
                            }
                            let relative = VirtualPath.relative(directory.path, to: root.path) ?? ""
                            let display = qualifyWithRootName
                                ? [root.name, relative].filter { !$0.isEmpty }.joined(separator: "/")
                                : relative
                            let visible = items
                                .filter { includeHidden || !$0.isHidden }
                                .sorted(by: FileSorter.foldersFirstByName)
                            var subdirectories: [ResourceRef] = []
                            for item in visible {
                                if item.kind == .directory {
                                    subdirectories.append(ResourceRef(directory.provider, item.path))
                                } else if !item.isDirectoryLike {
                                    batch.append(ListingEntry(item: item, provider: directory.provider,
                                                              container: directory, relativeDirectory: display))
                                }
                            }
                            // Reverse so the first subdirectory is scanned next (depth-first, in order).
                            pending.append(contentsOf: subdirectories.reversed())
                            flush(force: false)
                        }
                    }
                    flush(force: true)
                    continuation.finish()
                } catch {
                    flush(force: true)
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// From a projection, "back" opens the current row's own container with that row selected.
    public func backNavigation(from current: ListingEntry?) -> BackNavigation? {
        if let current {
            return BackNavigation(target: current.container, select: current.resource)
        }
        return BackNavigation(target: roots[0], select: nil)
    }
}

public extension AsyncThrowingStream where Element == [ListingEntry] {
    /// Drains the stream into one array (directory listings yield a single batch anyway).
    func collect() async throws -> [ListingEntry] {
        var all: [ListingEntry] = []
        for try await batch in self { all.append(contentsOf: batch) }
        return all
    }
}
