import Foundation

public enum SortKey: String, Sendable, CaseIterable, Codable {
    case name
    case ext
    case size
    case modified
    /// Relative directory (expanded listings), then name.
    case path
}

public struct SortOrder: Sendable, Hashable {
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
    public static func sort(_ entries: [ListingEntry], by order: SortOrder) -> [ListingEntry] {
        entries.sorted { lhs, rhs in
            let lhsFolder = lhs.item.isDirectoryLike, rhsFolder = rhs.item.isDirectoryLike
            if lhsFolder != rhsFolder { return lhsFolder }
            let result = compare(lhs, rhs, key: lhsFolder ? folderKey(order.key) : order.key)
            return order.ascending ? result == .orderedAscending : result == .orderedDescending
        }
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
