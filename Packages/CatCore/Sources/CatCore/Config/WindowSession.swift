import Foundation

/// The tabs open in both panels, saved while the app runs and restored on the next launch.
public struct WindowSession: Codable, Sendable, Equatable {
    public struct Tab: Codable, Sendable, Equatable {
        /// What the address bar accepts: a folder path or an address inside an archive.
        public var address: String
        public var showHidden: Bool
        public var treeMode: Bool

        public init(address: String, showHidden: Bool = false, treeMode: Bool = false) {
            self.address = address
            self.showHidden = showHidden
            self.treeMode = treeMode
        }
    }

    public struct Panel: Codable, Sendable, Equatable {
        public var tabs: [Tab]
        public var activeTab: Int

        public init(tabs: [Tab], activeTab: Int = 0) {
            self.tabs = tabs
            self.activeTab = activeTab
        }

        /// `activeTab` kept inside `tabs` (an edited or older file may disagree).
        public var activeIndex: Int { min(max(activeTab, 0), max(tabs.count - 1, 0)) }
    }

    public var left: Panel
    public var right: Panel
    public var rightIsActive: Bool

    public init(left: Panel, right: Panel, rightIsActive: Bool = false) {
        self.left = left
        self.right = right
        self.rightIsActive = rightIsActive
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// Nil when there is nothing usable (no data, unreadable data, or a panel without tabs).
    public static func decode(_ data: Data?) -> WindowSession? {
        guard let data, let session = try? JSONDecoder().decode(WindowSession.self, from: data),
              !session.left.tabs.isEmpty, !session.right.tabs.isEmpty else { return nil }
        return session
    }

    /// Where a restored tab starts on disk: the address itself when it is an existing local
    /// folder, otherwise its nearest existing parent folder (the folder was removed, or the
    /// address points into an archive, which needs resolving from there). Nil when nothing on
    /// the path exists any more.
    public static func startFolder(for address: String) -> (folder: String, isExact: Bool)? {
        var path = address.count > 1 && address.hasSuffix("/") ? String(address.dropLast()) : address
        guard path.hasPrefix("/") else { return nil }
        var isExact = true
        while true {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                return (path, isExact)
            }
            guard let parent = VirtualPath.parent(of: path) else { return nil }
            path = parent
            isExact = false
        }
    }
}
