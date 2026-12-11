import Foundation

/// Browses any container format through its flat entry list: builds the directory tree once
/// (normalized paths, `..` entries rejected, missing intermediate folders added) and extracts
/// single entries on demand.
public final class ArchiveFileSystemProvider: ExtractingProvider, @unchecked Sendable {
    public let id: String
    public let displayName: String
    /// The container file itself, on the provider it lives in (local disk or an outer archive).
    public let backing: ResourceRef

    private let reader: any ArchiveReader
    private let directories: [String: [FileItem]]
    private let entriesByPath: [String: ArchiveEntry]
    /// Serializes reader calls and guards the password / temp directory.
    private let lock = NSLock()
    private var password: String?
    private var temporaryDirectory: URL?
    /// Entries skipped while building the tree (unsafe paths); for diagnostics.
    public let rejectedEntries: [String]

    init(formatID: String, backing: ResourceRef, reader: any ArchiveReader, entries: [ArchiveEntry], password: String?) {
        self.id = "\(formatID):\(backing.externalAddress)"
        self.displayName = backing.name
        self.backing = backing
        self.reader = reader
        self.password = password
        let index = ArchiveIndex(entries)
        self.directories = index.directories
        self.entriesByPath = index.entries
        self.rejectedEntries = index.rejected
        if !index.rejected.isEmpty {
            Log.fileSystem.notice("\(backing.externalAddress, privacy: .public): skipped \(index.rejected.count) unsafe entries")
        }
    }

    deinit {
        if let temporaryDirectory { try? FileManager.default.removeItem(at: temporaryDirectory) }
    }

    public func list(_ path: String) async throws -> [FileItem] {
        let path = VirtualPath.normalize(path)
        guard let items = directories[path] else {
            throw entriesByPath[path] == nil ? FileSystemError.notFound(path) : FileSystemError.notADirectory(path)
        }
        return items
    }

    /// Leaving the archive's root lands in the folder holding the archive, on the archive file.
    public var exitTarget: BackNavigation? {
        let parent = backing.provider.parentPath(of: backing.path) ?? VirtualPath.root
        return BackNavigation(target: ResourceRef(backing.provider, parent), select: backing)
    }

    public func externalAddress(for path: String) -> String {
        backing.externalAddress + "!" + VirtualPath.normalize(path)
    }

    /// Password for encrypted entries, remembered for this process (set after a prompt).
    public var currentPassword: String? {
        get { lock.withLock { password } }
        set { lock.withLock { password = newValue } }
    }

    public var hasEncryptedEntries: Bool { entriesByPath.values.contains { $0.isEncrypted } }

    public func extractToTemporaryFile(_ path: String) async throws -> URL {
        let path = VirtualPath.normalize(path)
        guard let entry = entriesByPath[path], !entry.isDirectory else { throw FileSystemError.notFound(path) }
        return try await Task.detached(priority: .userInitiated) { [self] in
            try lock.withLock {
                let directory = try temporaryDirectoryLocked().appending(path: UUID().uuidString, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let destination = directory.appending(path: VirtualPath.lastComponent(path))
                try reader.extract(entry, to: destination, password: password)
                return destination
            }
        }.value
    }

    private func temporaryDirectoryLocked() throws -> URL {
        if let temporaryDirectory { return temporaryDirectory }
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "CatCommander", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        temporaryDirectory = directory
        return directory
    }
}

/// The tree built from a flat entry list.
struct ArchiveIndex {
    var directories: [String: [FileItem]] = [VirtualPath.root: []]
    var entries: [String: ArchiveEntry] = [:]
    var rejected: [String] = []

    init(_ list: [ArchiveEntry]) {
        var items: [String: FileItem] = [:]
        for var entry in list {
            guard let path = Self.normalize(entry.path) else {
                rejected.append(entry.path)
                continue
            }
            entry.path = path
            // Implicit parents first, so an explicit entry seen later can replace them.
            var parent = VirtualPath.parent(of: path)
            while let directory = parent, directory != VirtualPath.root, items[directory] == nil {
                items[directory] = FileItem(name: VirtualPath.lastComponent(directory), path: directory, kind: .directory)
                parent = VirtualPath.parent(of: directory)
            }
            if entry.isDirectory, let existing = items[path], existing.kind == .directory, entry.modified == nil {
                continue
            }
            entries[path] = entry
            items[path] = FileItem(
                name: VirtualPath.lastComponent(path),
                path: path,
                kind: entry.isDirectory ? .directory : entry.isSymlink ? .symlink : .file,
                size: entry.isDirectory ? nil : entry.size,
                packedSize: entry.isDirectory ? nil : entry.packedSize,
                modified: entry.modified,
                posixPermissions: entry.posixPermissions,
                isEncrypted: entry.isEncrypted
            )
        }
        for (path, item) in items {
            let parent = VirtualPath.parent(of: path) ?? VirtualPath.root
            directories[parent, default: []].append(item)
            if item.kind == .directory, directories[path] == nil { directories[path] = [] }
        }
    }

    /// Archive paths are untrusted: backslashes become slashes, `.` and empty parts drop out,
    /// and any `..` rejects the entry (path traversal).
    static func normalize(_ raw: String) -> String? {
        var components: [Substring] = []
        for part in raw.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { return nil }
            components.append(part)
        }
        guard !components.isEmpty else { return nil }
        return "/" + components.joined(separator: "/")
    }
}
