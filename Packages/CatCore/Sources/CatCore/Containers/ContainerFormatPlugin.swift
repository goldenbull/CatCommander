import Foundation

/// A file format that can be browsed like a folder (zip, 7z, ... later Mach-O segments).
///
/// Plugins only provide a flat entry list and single-entry extraction; `ArchiveFileSystemProvider`
/// builds the tree, so browsing, tree mode and expansion work for every format unchanged.
/// Registered at compile time: `registry.register(ZipPlugin())`.
public protocol ContainerFormatPlugin: Sendable {
    var id: String { get }
    /// Lowercased extensions without the dot; compound ones ("tar.gz") are allowed.
    var fileExtensions: [String] { get }
    /// Confirms the format from the first bytes of the file (at most `headerLength`).
    func canOpen(header: Data) -> Bool
    /// Parses the container. Throws `FileSystemError.passwordRequired` / `.wrongPassword` when
    /// the entry list itself is encrypted.
    func open(_ file: URL, password: String?) throws -> any ArchiveReader
}

public extension ContainerFormatPlugin {
    static var headerLength: Int { 32 }
}

/// An opened container. Must be safe to call from any thread (calls are serialized by the
/// provider, but not on a fixed thread).
public protocol ArchiveReader: AnyObject, Sendable {
    func entries() throws -> [ArchiveEntry]
    /// Writes one file entry's contents to `destination`. Throws `.passwordRequired` /
    /// `.wrongPassword` for encrypted entries.
    func extract(_ entry: ArchiveEntry, to destination: URL, password: String?) throws
}

/// One entry as stored in the container; paths are normalized by the provider.
public struct ArchiveEntry: Sendable, Hashable {
    public var path: String
    public var isDirectory: Bool
    public var isSymlink: Bool
    public var size: Int64?
    public var packedSize: Int64?
    public var modified: Date?
    public var posixPermissions: UInt16?
    public var isEncrypted: Bool
    /// Plugin-private locator (e.g. the index in the archive).
    public var index: Int

    public init(path: String, isDirectory: Bool, isSymlink: Bool = false, size: Int64? = nil, packedSize: Int64? = nil,
                modified: Date? = nil, posixPermissions: UInt16? = nil, isEncrypted: Bool = false, index: Int = 0) {
        self.path = path
        self.isDirectory = isDirectory
        self.isSymlink = isSymlink
        self.size = size
        self.packedSize = packedSize
        self.modified = modified
        self.posixPermissions = posixPermissions
        self.isEncrypted = isEncrypted
        self.index = index
    }
}

/// Adapts a format plugin to the registry's `ContainerOpener`.
public struct ArchiveContainerOpener: ContainerOpener {
    public let plugin: any ContainerFormatPlugin

    public init(_ plugin: any ContainerFormatPlugin) {
        self.plugin = plugin
    }

    public func handles(fileName: String) -> Bool {
        let lowered = fileName.lowercased()
        return plugin.fileExtensions.contains { lowered.hasSuffix("." + $0) && lowered.count > $0.count + 1 }
    }

    public func canOpen(_ file: URL) -> Bool {
        guard handles(fileName: file.lastPathComponent) else { return false }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 32)) ?? Data()
        return plugin.canOpen(header: header)
    }

    public func open(_ file: URL, backing: ResourceRef, password: String?) async throws -> any FileSystemProvider {
        let plugin = plugin
        return try await Task.detached(priority: .userInitiated) {
            let reader = try plugin.open(file, password: password)
            let entries = try reader.entries()
            return ArchiveFileSystemProvider(formatID: plugin.id, backing: backing, reader: reader,
                                             entries: entries, password: password)
        }.value
    }
}
