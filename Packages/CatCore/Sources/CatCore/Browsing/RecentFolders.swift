/// The Recent Folders list, shared by every panel and tab: most recent first, each folder once.
/// Arriving at a folder that is already listed moves it to the top.
@MainActor
public final class RecentFolders {
    public static let maxCount = 50

    /// External addresses, most recent first, unique.
    public private(set) var addresses: [String] = []

    /// Called after the list changes (the app saves it).
    public var onChange: (([String]) -> Void)?

    /// `addresses`: a saved list; duplicates and anything past `maxCount` are dropped.
    public init(addresses: [String] = []) {
        var seen = Set<String>()
        self.addresses = Array(addresses.filter { seen.insert($0).inserted }.prefix(Self.maxCount))
    }

    public func remember(_ address: String) {
        guard addresses.first != address else { return }
        addresses.removeAll { $0 == address }
        addresses.insert(address, at: 0)
        if addresses.count > Self.maxCount { addresses.removeLast(addresses.count - Self.maxCount) }
        onChange?(addresses)
    }
}
