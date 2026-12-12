import Darwin
import Foundation

/// The local disk. Uses `lstat` per entry (size, times, mode, BSD hidden flag in one syscall)
/// and asks LaunchServices about packages only for directories whose name has an extension.
public final class LocalFileSystemProvider: FileSystemProvider {
    public static let shared = LocalFileSystemProvider()

    public let id = "local"
    public let displayName = "Local"

    public init() {}

    public func list(_ path: String) async throws -> [FileItem] {
        try await Task.detached(priority: .userInitiated) {
            try Self.listSync(path)
        }.value
    }

    public func externalAddress(for path: String) -> String { path }

    public func localURL(for path: String) -> URL? { URL(filePath: path) }

    /// Metadata for one path (used to resolve typed addresses).
    public func item(at path: String) throws -> FileItem {
        guard let item = Self.makeItem(name: VirtualPath.lastComponent(path), path: path) else {
            throw FileSystemError.notFound(path)
        }
        return item
    }

    static func listSync(_ path: String) throws -> [FileItem] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: path)
        } catch let error as CocoaError {
            throw Self.translate(error, path: path)
        }
        return names.compactMap { name in
            makeItem(name: name, path: VirtualPath.join(path, name))
        }
    }

    static func makeItem(name: String, path: String) -> FileItem? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }

        let fileType = info.st_mode & S_IFMT
        var kind: FileItemKind = fileType == S_IFDIR ? .directory : fileType == S_IFLNK ? .symlink : .file
        var isDirectoryLike = kind == .directory
        var linkTarget: String?

        if kind == .symlink {
            linkTarget = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
            var targetInfo = stat()
            if stat(path, &targetInfo) == 0, targetInfo.st_mode & S_IFMT == S_IFDIR {
                isDirectoryLike = true
            }
        } else if kind == .directory, name.contains("."), isPackage(path) {
            kind = .package
            isDirectoryLike = false
        }

        let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
            + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
        let isHidden = name.hasPrefix(".") || (info.st_flags & UInt32(UF_HIDDEN)) != 0

        return FileItem(
            name: name,
            path: path,
            kind: kind,
            isDirectoryLike: isDirectoryLike,
            size: kind == .file || (kind == .symlink && !isDirectoryLike) ? Int64(info.st_size) : nil,
            modified: modified,
            isHidden: isHidden,
            posixPermissions: UInt16(info.st_mode & 0o7777),
            linkTarget: linkTarget
        )
    }

    private static func isPackage(_ path: String) -> Bool {
        (try? URL(filePath: path).resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
    }

    private static func translate(_ error: CocoaError, path: String) -> FileSystemError {
        switch error.code {
        case .fileReadNoSuchFile, .fileNoSuchFile: .notFound(path)
        case .fileReadNoPermission: .accessDenied(path)
        default:
            if (error.underlying as? POSIXError)?.code == .ENOTDIR { .notADirectory(path) }
            else { .failed(error.localizedDescription) }
        }
    }
}

private extension CocoaError {
    var underlying: Error? { userInfo[NSUnderlyingErrorKey] as? Error }
}

extension LocalFileSystemProvider {
    /// A file URL's path as panels and addresses write it: standardized, not percent-encoded, no
    /// trailing "/" (except the root).
    public static func path(of url: URL) -> String {
        VirtualPath.normalize(url.standardizedFileURL.path(percentEncoded: false))
    }

    /// A file URL as a location on the local provider.
    public func ref(_ url: URL) -> ResourceRef {
        ResourceRef(self, Self.path(of: url))
    }
}
