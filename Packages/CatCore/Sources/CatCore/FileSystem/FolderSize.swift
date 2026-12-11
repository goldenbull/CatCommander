import Foundation

/// The total size of everything under a folder, as Space shows it in the size column
/// (TC's "calculate occupied space").
///
/// Counts the logical size of every file below the folder, hidden ones and package contents
/// included. Symlinks are counted as links, never followed; a file with several hard links
/// counts once. Unreadable subfolders are skipped.
public enum FolderSize {
    public static func total(of folder: ResourceRef) async throws -> Int64 {
        if let url = folder.localURL {
            let task = Task.detached(priority: .userInitiated) { try local(url) }
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        }
        return try await viaProvider(folder)
    }

    /// Local folders: one enumerator walk, much faster than listing folder by folder.
    private static func local(_ url: URL) throws -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .linkCountKey, .fileResourceIdentifierKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys,
                                                              options: [], errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        var seenHardLinks = Set<NSObject>()
        var count = 0
        for case let file as URL in enumerator {
            count += 1
            if count % 1024 == 0 { try Task.checkCancellation() }
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            if let links = values.linkCount, links > 1, let id = values.fileResourceIdentifier as? NSObject {
                guard seenHardLinks.insert(id).inserted else { continue }
            }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    /// Archives and other providers: walk the listings.
    private static func viaProvider(_ folder: ResourceRef) async throws -> Int64 {
        var total: Int64 = 0
        var pending = [folder.path]
        while let path = pending.popLast() {
            try Task.checkCancellation()
            let items: [FileItem]
            do {
                items = try await folder.provider.list(path)
            } catch {
                if path == folder.path { throw error }
                continue
            }
            for item in items {
                switch item.kind {
                case .directory, .package: pending.append(item.path)
                case .symlink: continue
                case .file: total += item.size ?? 0
                }
            }
        }
        return total
    }
}
