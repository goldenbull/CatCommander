import Darwin
import Foundation

/// Packs local files and folders into a new archive. The archive is written to a hidden
/// temporary file next to `destination` and only renamed into place once complete, so a
/// cancelled or failed run leaves nothing behind and never damages an existing file.
///
/// An existing file at `destination` asks `handlers.conflict`, as a copy does; unreadable items
/// ask `handlers.error` (skip, retry or cancel) before anything is written.
public final class ArchiveCompression: Sendable {
    public let sources: [ResourceRef]
    public let destination: URL
    public let format: any ArchiveFormatWriter

    public init(sources: [ResourceRef], destination: URL, format: any ArchiveFormatWriter) {
        self.sources = sources
        self.destination = destination.standardizedFileURL
        self.format = format
    }

    // MARK: - Names

    /// The archive name the dialog suggests, without extension: a single item's name (a file's
    /// without its extension), else the name of the folder holding the items.
    public static func suggestedBaseName(for sources: [URL]) -> String {
        if sources.count == 1, let source = sources.first {
            let name = source.lastPathComponent
            let isDirectory = (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if !isDirectory, let dot = name.lastIndex(of: "."), dot != name.startIndex {
                return String(name[..<dot])
            }
            return name.isEmpty || name == "/" ? "Archive" : name
        }
        let parents = Set(sources.map { $0.deletingLastPathComponent().standardizedFileURL.path(percentEncoded: false) })
        if parents.count == 1, let parent = sources.first?.deletingLastPathComponent().standardizedFileURL {
            let name = parent.lastPathComponent
            if !name.isEmpty, name != "/" { return name }
        }
        return "Archive"
    }

    /// `name` with `format`'s extension: kept when already there, otherwise appended.
    public static func fileName(_ name: String, format: any ArchiveFormatWriter) -> String {
        let suffix = "." + format.archiveExtension
        return name.lowercased().hasSuffix(suffix) && name.count > suffix.count ? name : name + suffix
    }

    /// Reads the path typed in the Compress dialog: absolute (or `~`), the format's extension
    /// added when missing, in a folder that exists. Changes nothing on disk.
    public static func resolveDestination(typed: String, format: any ArchiveFormatWriter) throws -> URL {
        let path = ProviderRegistry.expandTilde(typed.trimmingCharacters(in: .whitespaces))
        guard path.hasPrefix("/") else { throw FileSystemError.failed("The archive must be an absolute path: \(typed)") }
        guard !path.hasSuffix("/") else { throw FileSystemError.failed("The archive needs a file name") }
        let url = URL(filePath: path).standardizedFileURL
        let name = fileName(url.lastPathComponent, format: format)
        try FileNames.validate(name)
        let parent = url.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path(percentEncoded: false), isDirectory: &isDirectory),
              isDirectory.boolValue else { throw FileSystemError.notFound(parent.path(percentEncoded: false)) }
        return parent.appending(path: name)
    }

    // MARK: - Running

    /// What can be known up front: local sources, distinct names, and an archive that isn't one
    /// of the sources or inside a folder being packed.
    public func validate() throws {
        guard !sources.isEmpty else { throw FileSystemError.failed("Nothing to compress") }
        try FileNames.validate(destination.lastPathComponent)
        let target = LocalFileSystemProvider.path(of: destination)
        var names = Set<String>()
        for source in sources {
            guard let url = source.localURL else {
                throw FileSystemError.unsupported("Only items on disk can be compressed")
            }
            let path = LocalFileSystemProvider.path(of: url)
            if path == target {
                throw FileSystemError.failed("“\(source.name)” can't be compressed onto itself")
            }
            if target.hasPrefix(path + "/") {
                throw FileSystemError.failed("The archive can't go inside “\(source.name)”, which is being compressed")
            }
            if !names.insert(url.lastPathComponent).inserted {
                throw FileSystemError.failed("Two items are named “\(url.lastPathComponent)”; an archive can hold only one")
            }
        }
    }

    /// `completed`: the sources packed in full (nothing inside skipped). `skipped` counts skipped
    /// items, plus 1 when the existing archive was kept.
    public func run(handlers: TransferHandlers) async throws -> TransferResult {
        try validate()
        let runner = CompressionRunner(compression: self, handlers: handlers)
        return try await withTaskCancellationHandler {
            try await runner.run()
        } onCancel: {
            runner.cancel()
        }
    }
}

private final class CompressionRunner: @unchecked Sendable {
    let compression: ArchiveCompression
    let handlers: TransferHandlers
    private let cancelFlag = CancelFlag()
    private let lock = NSLock()
    private var monitor: ArchiveWriteMonitor?
    private var skipAllErrors = false
    private var result = TransferResult()

    init(compression: ArchiveCompression, handlers: TransferHandlers) {
        self.compression = compression
        self.handlers = handlers
    }

    func cancel() {
        cancelFlag.set()
        lock.withLock { monitor }?.cancel()
    }

    func run() async throws -> TransferResult {
        do {
            let items = try await scan()
            guard !items.isEmpty else { return result }
            guard try await resolveConflict() else { return result }
            try await write(items)
            result.completed = compression.sources.filter { !incomplete.contains($0) }
        } catch is CancellationError {
            result.cancelled = true
            result.completed = []
        }
        return result
    }

    // MARK: - Scanning

    /// Sources with something inside that was skipped.
    private var incomplete = Set<ResourceRef>()

    func scan() async throws -> [ArchiveWriteItem] {
        var items: [ArchiveWriteItem] = []
        for source in compression.sources {
            guard let url = source.localURL else { continue }
            let complete = try await add(url, as: url.lastPathComponent, to: &items)
            if !complete { incomplete.insert(source) }
        }
        handlers.progress(TransferProgress(totalBytes: items.reduce(0) { $0 + $1.size },
                                           totalFiles: items.filter { $0.kind != .directory }.count))
        return items
    }

    /// Adds `url` and, for a folder, everything in it (sorted by name). False: something was skipped.
    private func add(_ url: URL, as archivePath: String, to items: inout [ArchiveWriteItem]) async throws -> Bool {
        try checkCancelled()
        let path = url.path(percentEncoded: false)
        while true {
            do {
                var info = stat()
                guard lstat(path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                                    + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
                let permissions = UInt16(info.st_mode & 0o7777)
                switch info.st_mode & S_IFMT {
                case S_IFDIR:
                    let children = try FileManager.default.contentsOfDirectory(atPath: path).sorted()
                    items.append(ArchiveWriteItem(url: url, archivePath: archivePath, kind: .directory,
                                                  modified: modified, permissions: permissions))
                    var complete = true
                    for child in children {
                        let ok = try await add(url.appending(path: child), as: archivePath + "/" + child, to: &items)
                        complete = complete && ok
                    }
                    return complete
                case S_IFLNK:
                    items.append(ArchiveWriteItem(url: url, archivePath: archivePath, kind: .symlink,
                                                  modified: modified, permissions: permissions))
                    return true
                case S_IFREG:
                    guard access(path, R_OK) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES) }
                    items.append(ArchiveWriteItem(url: url, archivePath: archivePath, kind: .file, size: Int64(info.st_size),
                                                  modified: modified, permissions: permissions))
                    return true
                default:
                    // Sockets, pipes and devices have no contents to store.
                    throw FileSystemError.unsupported("“\(url.lastPathComponent)” isn't a file or folder")
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                switch try await askAboutError(url.lastPathComponent, error) {
                case .retry: continue
                default:
                    result.skipped += 1
                    return false
                }
            }
        }
    }

    // MARK: - Writing

    /// True: go ahead (nothing there, or overwrite). False: keep the existing archive.
    private func resolveConflict() async throws -> Bool {
        let destination = compression.destination
        var info = stat()
        guard lstat(destination.path(percentEncoded: false), &info) == 0 else { return true }
        let isDirectory = info.st_mode & S_IFMT == S_IFDIR
        let newArchive = FileItem(name: destination.lastPathComponent, path: destination.path(percentEncoded: false), kind: .file)
        let conflict = TransferConflict(
            source: newArchive, destination: destination,
            destinationSize: isDirectory ? nil : Int64(info.st_size),
            destinationModified: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)),
            destinationIsDirectory: isDirectory)
        switch await handlers.conflict(conflict).0 {
        case .overwrite: return true
        case .skip:
            result.skipped += 1
            return false
        case .cancel: throw CancellationError()
        }
    }

    private func write(_ items: [ArchiveWriteItem]) async throws {
        let destination = compression.destination
        let format = compression.format
        let progress = handlers.progress
        while true {
            try checkCancelled()
            let monitor = ArchiveWriteMonitor(totalFiles: items.filter { $0.kind != .directory }.count,
                                              totalBytes: items.reduce(0) { $0 + $1.size }, report: progress)
            lock.withLock { self.monitor = monitor }
            if cancelFlag.isSet { monitor.cancel() }
            let partial = destination.deletingLastPathComponent()
                .appending(path: ".\(destination.lastPathComponent).\(UUID().uuidString.prefix(8)).partial")
            do {
                try await Task.detached(priority: .userInitiated) {
                    try format.write(items, to: partial, monitor: monitor)
                }.value
                try monitor.checkCancelled()
                try Self.moveIntoPlace(partial, destination)
                monitor.flush()
                return
            } catch {
                try? FileManager.default.removeItem(at: partial)
                if error is CancellationError || monitor.isCancelled { throw CancellationError() }
                switch try await askAboutError(destination.lastPathComponent, error) {
                case .retry: continue
                default:
                    result.skipped += 1
                    incomplete.formUnion(compression.sources)
                    return
                }
            }
        }
    }

    /// Replaces whatever is at `destination` (the user chose to overwrite) with the new archive.
    private static func moveIntoPlace(_ partial: URL, _ destination: URL) throws {
        var info = stat()
        let target = destination.path(percentEncoded: false)
        if lstat(target, &info) == 0, info.st_mode & S_IFMT == S_IFDIR {
            try FileManager.default.removeItem(at: destination)
        }
        // rename(2) swaps a file atomically.
        guard rename(partial.path(percentEncoded: false), target) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        // Some writers (PLzma) leave the file dated 1970: a new archive is modified now.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: target)
    }

    // MARK: - Questions

    private func askAboutError(_ name: String, _ error: any Error) async throws -> ErrorResolution {
        if skipAllErrors { return .skip }
        let answer = await handlers.error(name, error)
        switch answer.0 {
        case .cancel: throw CancellationError()
        case .skip: if answer.applyToAll { skipAllErrors = true }
        case .retry: break
        }
        return answer.0
    }

    private func checkCancelled() throws {
        if cancelFlag.isSet || Task.isCancelled { throw CancellationError() }
    }
}
