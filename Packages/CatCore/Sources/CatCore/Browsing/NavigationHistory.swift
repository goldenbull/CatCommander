/// Per-tab back/forward stacks, like a browser. (Recent Folders is shared by all tabs:
/// `RecentFolders`.) Locations are external addresses, re-resolved through `ProviderRegistry`
/// when revisited.
public struct NavigationHistory: Sendable, Equatable {
    public private(set) var back: [String] = []
    public private(set) var forward: [String] = []

    public init() {}

    /// Records a fresh navigation (not a back/forward step): `current` goes onto the back stack
    /// and the forward stack is dropped, like a browser.
    public mutating func visit(_ address: String, from current: String?) {
        if let current, current != address {
            back.append(current)
            forward.removeAll()
        }
    }

    public mutating func goBack(from current: String) -> String? {
        guard let target = back.popLast() else { return nil }
        forward.append(current)
        return target
    }

    public mutating func goForward(from current: String) -> String? {
        guard let target = forward.popLast() else { return nil }
        back.append(current)
        return target
    }
}
