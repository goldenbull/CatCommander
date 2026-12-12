import Foundation

/// Where Extract puts an archive's contents. The extraction itself is a `FileTransfer` copy of
/// the archive's top-level entries (conflicts, errors, passwords and progress as for any copy).
public enum ArchiveExtraction {
    /// The folder an archive's contents go into: its name without the archive extension
    /// ("photos.zip" → "photos", "logs.tar.gz" → "logs").
    public static func folderName(forArchiveNamed name: String) -> String {
        var base = name
        if let dot = base.lastIndex(of: "."), dot != base.startIndex {
            base = String(base[..<dot])
            if base.lowercased().hasSuffix(".tar"), base.count > 4 { base = String(base.dropLast(4)) }
        }
        return base.isEmpty || base == name ? name + " contents" : base
    }

    /// Extracting into `base`: an archive holding a single top-level item (usually its own
    /// folder) goes straight into `base`; anything else gets a folder named after the archive,
    /// created as needed. An existing folder is merged into, as copying does.
    public static func target(forArchiveNamed name: String, topLevelCount: Int, in base: URL) -> TransferTarget {
        if topLevelCount == 1 { return TransferTarget(directory: base, createsDirectory: true) }
        return TransferTarget(directory: base.appending(path: folderName(forArchiveNamed: name), directoryHint: .isDirectory),
                              createsDirectory: true)
    }

    /// The folder typed in the Extract dialog: absolute (or `~`). It may not exist yet.
    public static func resolveBase(typed: String) throws -> URL {
        let path = ProviderRegistry.expandTilde(typed.trimmingCharacters(in: .whitespaces))
        guard path.hasPrefix("/") else { throw FileSystemError.failed("The folder must be an absolute path: \(typed)") }
        let url = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
        var isDirectory: ObjCBool = false
        // Without the trailing slash: "a.txt/" would hide an existing file.
        let plain = LocalFileSystemProvider.path(of: url)
        if FileManager.default.fileExists(atPath: plain, isDirectory: &isDirectory), !isDirectory.boolValue {
            throw FileSystemError.notADirectory(plain)
        }
        return url
    }
}
