import Foundation

/// A folder the user added to the Favorites menu (Cmd+D).
public struct FavoriteFolder: Codable, Sendable, Hashable {
    public var name: String
    /// What the address bar accepts: a path, or an address into an archive (`a.zip!/docs`).
    public var address: String

    public init(name: String, address: String) {
        self.name = name
        self.address = address
    }
}

/// The user's favorite folders, kept in `favorites.json` next to config.yaml. The app writes
/// this file itself (config.yaml stays the user's), but it is plain JSON and fine to edit:
///
///     { "folders": [ { "name": "src", "address": "/Users/me/src" } ] }
public struct FavoriteFolders: Sendable, Equatable {
    public private(set) var folders: [FavoriteFolder]

    public init(folders: [FavoriteFolder] = []) {
        self.folders = folders
    }

    private struct File: Codable {
        var folders: [FavoriteFolder]
    }

    /// An absent file is an empty list; an unreadable one throws.
    public static func load(from url: URL) throws -> FavoriteFolders {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return FavoriteFolders() }
        let data = try Data(contentsOf: url)
        return FavoriteFolders(folders: try JSONDecoder().decode(File.self, from: data).folders)
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(File(folders: folders)).write(to: url, options: .atomic)
    }

    public func contains(address: String) -> Bool {
        folders.contains { Self.same($0.address, address) }
    }

    /// Appends `address` unless it is already there.
    public mutating func add(address: String, name: String) {
        guard !contains(address: address) else { return }
        folders.append(FavoriteFolder(name: name.isEmpty ? address : name, address: address))
    }

    public mutating func remove(address: String) {
        folders.removeAll { Self.same($0.address, address) }
    }

    /// "/a/b/" and "/a/b" are the same folder.
    private static func same(_ lhs: String, _ rhs: String) -> Bool {
        normalized(lhs) == normalized(rhs)
    }

    private static func normalized(_ address: String) -> String {
        address.count > 1 && address.hasSuffix("/") ? String(address.dropLast()) : address
    }
}
