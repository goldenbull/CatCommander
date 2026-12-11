/// Per-tab history: back/forward stacks plus a most-recently-used list for the history dropdown.
/// Locations are external addresses, re-resolved through `ProviderRegistry` when revisited.
public struct NavigationHistory: Sendable, Equatable {
    public static let maxRecent = 50

    public private(set) var back: [String] = []
    public private(set) var forward: [String] = []
    /// Most recent first, unique.
    public private(set) var recent: [String] = []

    public init() {}

    /// Records a fresh navigation (not a back/forward step): `current` goes onto the back stack
    /// and the forward stack is dropped, like a browser.
    public mutating func visit(_ address: String, from current: String?) {
        if let current, current != address {
            back.append(current)
            forward.removeAll()
        }
        remember(address)
    }

    /// Records arriving somewhere without touching back/forward (first load, history jumps).
    public mutating func remember(_ address: String) {
        recent.removeAll { $0 == address }
        recent.insert(address, at: 0)
        if recent.count > Self.maxRecent { recent.removeLast(recent.count - Self.maxRecent) }
    }

    public mutating func goBack(from current: String) -> String? {
        guard let target = back.popLast() else { return nil }
        forward.append(current)
        remember(target)
        return target
    }

    public mutating func goForward(from current: String) -> String? {
        guard let target = forward.popLast() else { return nil }
        back.append(current)
        remember(target)
        return target
    }
}
