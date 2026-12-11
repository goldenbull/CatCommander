import Foundation

public enum SortKey: String, Sendable, CaseIterable, Codable {
    case name
    case ext
    case size
    case modified
    /// Relative directory (expanded listings), then name.
    case path
}

public struct FileSortOrder: Sendable, Hashable {
    public var key: SortKey
    public var ascending: Bool

    public init(key: SortKey = .name, ascending: Bool = true) {
        self.key = key
        self.ascending = ascending
    }
}

/// Total Commander ordering: folders always above files (the direction flips each group, never
/// the grouping); names compare like Finder ("file2" before "file10").
public enum FileSorter {
    public static func sort(_ entries: [ListingEntry], by order: FileSortOrder) -> [ListingEntry] {
        entries.sorted { inOrder($0, $1, order) }
    }

    /// The ordering predicate behind `sort`.
    public static func inOrder(_ lhs: ListingEntry, _ rhs: ListingEntry, _ order: FileSortOrder) -> Bool {
        let lhsFolder = lhs.item.isDirectoryLike, rhsFolder = rhs.item.isDirectoryLike
        if lhsFolder != rhsFolder { return lhsFolder }
        let result = compare(lhs, rhs, key: lhsFolder ? folderKey(order.key) : order.key)
        return order.ascending ? result == .orderedAscending : result == .orderedDescending
    }

    /// Merges a new batch into an already sorted array while an expansion streams in. Each new
    /// row finds its place by binary search, then the result is assembled from slices: O(k log n)
    /// comparisons per batch instead of re-sorting (or comparing against) everything.
    public static func merge(_ sorted: [ListingEntry], with batch: [ListingEntry], by order: FileSortOrder) -> [ListingEntry] {
        let incoming = sort(batch, by: order)
        guard !sorted.isEmpty else { return incoming }
        var result: [ListingEntry] = []
        result.reserveCapacity(sorted.count + incoming.count)
        var copied = 0
        for entry in incoming {
            // Upper bound: ties keep existing rows first, so earlier rows never move.
            var low = copied, high = sorted.count
            while low < high {
                let mid = (low + high) / 2
                if inOrder(entry, sorted[mid], order) { high = mid } else { low = mid + 1 }
            }
            result.append(contentsOf: sorted[copied..<low])
            result.append(entry)
            copied = low
        }
        result.append(contentsOf: sorted[copied...])
        return result
    }

    static func foldersFirstByName(_ lhs: FileItem, _ rhs: FileItem) -> Bool {
        if lhs.isDirectoryLike != rhs.isDirectoryLike { return lhs.isDirectoryLike }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    /// Folders have no size or extension, so those keys fall back to name.
    private static func folderKey(_ key: SortKey) -> SortKey {
        key == .size || key == .ext ? .name : key
    }

    private static func compare(_ lhs: ListingEntry, _ rhs: ListingEntry, key: SortKey) -> ComparisonResult {
        let primary: ComparisonResult = switch key {
        case .name: .orderedSame
        case .ext: lhs.item.fileExtension.localizedStandardCompare(rhs.item.fileExtension)
        case .size: compareValues(lhs.item.size ?? -1, rhs.item.size ?? -1)
        case .modified: compareValues(lhs.item.modified ?? .distantPast, rhs.item.modified ?? .distantPast)
        case .path: lhs.relativeDirectory.localizedStandardCompare(rhs.relativeDirectory)
        }
        if primary != .orderedSame { return primary }
        let byName = lhs.item.name.localizedStandardCompare(rhs.item.name)
        if byName != .orderedSame { return byName }
        return lhs.relativeDirectory.localizedStandardCompare(rhs.relativeDirectory)
    }

    private static func compareValues<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        lhs < rhs ? .orderedAscending : lhs > rhs ? .orderedDescending : .orderedSame
    }
}
