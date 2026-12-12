import Darwin
import Foundation

public enum TransferKind: Sendable {
    case copy
    case move

    public var verb: String { self == .copy ? "Copy" : "Move" }
}

/// Where a copy/move goes: into `directory`, under the source's own name or `newName` (only for
/// a single source). `createsDirectory`: the folder doesn't exist yet and the transfer creates
/// it (with any missing parents) once it starts copying.
public struct TransferTarget: Sendable, Equatable {
    public let directory: URL
    public let newName: String?
    public let createsDirectory: Bool

    public init(directory: URL, newName: String? = nil, createsDirectory: Bool = false) {
        self.directory = directory
        self.newName = newName
        self.createsDirectory = createsDirectory
    }

    /// Reads a target typed in the copy/move dialog, TC-style: an existing folder means "into
    /// it"; otherwise one source is copied under that name (its parent must exist), and several
    /// sources go into a folder of that name, which the transfer creates. Changes nothing on disk.
    public static func resolve(typed: String, sourceCount: Int) throws -> TransferTarget {
        let path = ProviderRegistry.expandTilde(typed.trimmingCharacters(in: .whitespaces))
        guard path.hasPrefix("/") else { throw FileSystemError.failed("The target must be an absolute path: \(typed)") }
        let url = URL(filePath: path).standardizedFileURL
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) {
            if isDirectory.boolValue { return TransferTarget(directory: url) }
            if sourceCount == 1 { return TransferTarget(directory: url.deletingLastPathComponent(), newName: url.lastPathComponent) }
            throw FileSystemError.notADirectory(url.path(percentEncoded: false))
        }
        if sourceCount == 1, !typed.hasSuffix("/") {
            let parent = url.deletingLastPathComponent()
            guard FileManager.default.fileExists(atPath: parent.path(percentEncoded: false), isDirectory: &isDirectory),
                  isDirectory.boolValue else { throw FileSystemError.notFound(parent.path(percentEncoded: false)) }
            return TransferTarget(directory: parent, newName: url.lastPathComponent)
        }
        return TransferTarget(directory: url, createsDirectory: true)
    }
}

public struct TransferProgress: Sendable, Equatable {
    public var totalBytes: Int64 = 0
    public var totalFiles = 0
    public var doneBytes: Int64 = 0
    public var doneFiles = 0
    /// Name of the item being copied right now.
    public var currentName = ""
}

/// An item about to be written over.
public struct TransferConflict: Sendable {
    public let source: FileItem
    public let destination: URL
    public let destinationSize: Int64?
    public let destinationModified: Date?
    public let destinationIsDirectory: Bool
}

public enum ConflictResolution: Sendable {
    case overwrite
    case skip
    case cancel
}

public enum ErrorResolution: Sendable {
    case retry
    case skip
    case cancel
}

/// How the UI takes part in a transfer. The answers' `applyToAll` makes the transfer stop asking
/// for the same kind of question.
public struct TransferHandlers: Sendable {
    public var conflict: @Sendable (TransferConflict) async -> (ConflictResolution, applyToAll: Bool)
    public var error: @Sendable (_ name: String, _ error: any Error) async -> (ErrorResolution, applyToAll: Bool)
    /// Called from the transfer's thread, at most every 50 ms plus once at the end.
    public var progress: @Sendable (TransferProgress) -> Void
    /// The password of an archive whose entries are encrypted (its name, whether the last one
    /// was wrong). Nil cancels the transfer.
    public var password: @Sendable (_ archiveName: String, _ wrongPassword: Bool) async -> String?

    public init(conflict: @escaping @Sendable (TransferConflict) async -> (ConflictResolution, applyToAll: Bool),
                error: @escaping @Sendable (String, any Error) async -> (ErrorResolution, applyToAll: Bool),
                progress: @escaping @Sendable (TransferProgress) -> Void,
                password: @escaping @Sendable (String, Bool) async -> String? = { _, _ in nil }) {
        self.conflict = conflict
        self.error = error
        self.progress = progress
        self.password = password
    }
}

public struct TransferResult: Sendable {
    /// Top-level sources that were copied/moved completely (nothing inside skipped or failed).
    public var completed: [ResourceRef] = []
    public var skipped = 0
    public var cancelled = false
}

/// Copies or moves items into a local folder. Sources may be local or inside an archive (copy
/// only: those are extracted). Folders merge into existing folders; an existing file asks
/// `handlers.conflict`. Local files are cloned where the volume allows (APFS), otherwise copied
/// with their metadata; symlinks are copied as links. A move within a volume is a rename; across
/// volumes it is a copy followed by deleting what was copied.
public final class FileTransfer: Sendable {
    public let kind: TransferKind
    public let sources: [ResourceRef]
    public let target: TransferTarget

    public init(kind: TransferKind, sources: [ResourceRef], target: TransferTarget) {
        self.kind = kind
        self.sources = sources
        self.target = target
    }

    /// Checks what can be known up front: moves need local sources, nothing goes onto itself or
    /// into its own subfolder.
    public func validate() throws {
        guard !sources.isEmpty else { throw FileSystemError.failed("Nothing to \(kind.verb.lowercased())") }
        if target.newName != nil, sources.count > 1 {
            throw FileSystemError.failed("Several items can only go into a folder")
        }
        if let newName = target.newName { try FileNames.validate(newName) }
        let directory = LocalFileSystemProvider.path(of: target.directory)
        for source in sources {
            guard let local = source.localURL.map(LocalFileSystemProvider.path(of:)) else {
                if kind == .move { throw FileSystemError.unsupported("Items inside archives can only be copied, not moved") }
                continue
            }
            let destination = VirtualPath.join(directory, target.newName ?? source.name)
            if destination == local {
                throw FileSystemError.failed("“\(source.name)” can't be \(kind == .copy ? "copied" : "moved") onto itself")
            }
            if directory == local || directory.hasPrefix(local + "/") {
                throw FileSystemError.failed("“\(source.name)” can't be \(kind == .copy ? "copied" : "moved") into itself")
            }
        }
    }

    public func run(handlers: TransferHandlers) async throws -> TransferResult {
        try validate()
        let runner = TransferRunner(transfer: self, handlers: handlers)
        return try await withTaskCancellationHandler {
            try await runner.run()
        } onCancel: {
            runner.cancelFlag.set()
        }
    }
}

/// One scanned source item with its subtree.
private final class TransferNode {
    let item: FileItem
    let resource: ResourceRef
    var children: [TransferNode] = []

    init(item: FileItem, resource: ResourceRef) {
        self.item = item
        self.resource = resource
    }

    /// Folders and packages are walked; symlinks are copied as links, never followed.
    var isFolder: Bool { item.kind == .directory || item.kind == .package }

    var bytes: Int64 { isFolder ? children.reduce(0) { $0 + $1.bytes } : max(item.size ?? 0, 0) }
}

final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
}

private final class TransferRunner: @unchecked Sendable {
    let transfer: FileTransfer
    let handlers: TransferHandlers
    let cancelFlag = CancelFlag()
    private var progress = TransferProgress()
    private var lastReport = ContinuousClock.now - .seconds(1)
    private var conflictPolicy: ConflictResolution?
    private var skipAllErrors = false
    private var result = TransferResult()

    init(transfer: FileTransfer, handlers: TransferHandlers) {
        self.transfer = transfer
        self.handlers = handlers
    }

    func run() async throws -> TransferResult {
        var roots: [TransferNode] = []
        for source in transfer.sources {
            try checkCancelled()
            let item = try await Self.item(for: source)
            let node = TransferNode(item: item, resource: source)
            try await scan(node)
            roots.append(node)
        }
        report(force: true)
        // Only now, so a failed scan leaves nothing behind.
        if transfer.target.createsDirectory {
            try FileManager.default.createDirectory(at: transfer.target.directory, withIntermediateDirectories: true)
        }

        do {
            for root in roots {
                let destination = transfer.target.directory.appending(path: transfer.target.newName ?? root.item.name)
                let complete = try await transferRoot(root, to: destination)
                if complete { result.completed.append(root.resource) }
            }
        } catch is CancellationError {
            result.cancelled = true
        }
        report(force: true)
        return result
    }

    // MARK: - Scanning

    private static func item(for resource: ResourceRef) async throws -> FileItem {
        if let local = resource.provider as? LocalFileSystemProvider {
            return try local.item(at: resource.path)
        }
        guard let parent = resource.provider.parentPath(of: resource.path),
              let item = try await resource.provider.list(parent).first(where: { $0.path == resource.path }) else {
            throw FileSystemError.notFound(resource.externalAddress)
        }
        return item
    }

    private func scan(_ node: TransferNode) async throws {
        if node.isFolder {
            let items = try await node.resource.provider.list(node.resource.path)
            for item in items.sorted(by: { $0.name < $1.name }) {
                try checkCancelled()
                let child = TransferNode(item: item, resource: ResourceRef(node.resource.provider, item.path))
                try await scan(child)
                node.children.append(child)
            }
        } else {
            progress.totalFiles += 1
            progress.totalBytes += node.bytes
        }
    }

    // MARK: - Transfer

    /// Returns whether the whole subtree arrived.
    private func transferRoot(_ node: TransferNode, to destination: URL) async throws -> Bool {
        if transfer.kind == .move, let source = node.resource.localURL, !exists(destination) {
            // Same volume: one rename moves the whole tree.
            if rename(source.path(percentEncoded: false), destination.path(percentEncoded: false)) == 0 {
                completed(node)
                return true
            }
            if errno != EXDEV {
                let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                return try await handleError(node.item.name, error) { try await self.transferRoot(node, to: destination) }
            }
        }
        let complete = try await copy(node, to: destination)
        if transfer.kind == .move, complete, let source = node.resource.localURL {
            return try await attempt(node.item.name) { try FileManager.default.removeItem(at: source) }
        }
        return complete
    }

    private func copy(_ node: TransferNode, to destination: URL) async throws -> Bool {
        try checkCancelled()
        progress.currentName = node.item.name
        if node.isFolder {
            if let existing = Self.destinationInfo(destination) {
                if !existing.isDirectory {
                    guard try await resolveConflict(node, destination, existing) else {
                        skip(node)
                        return false
                    }
                    guard try await attempt(node.item.name, { try FileManager.default.removeItem(at: destination) }) else {
                        skip(node)
                        return false
                    }
                } else {
                    return try await copyChildren(of: node, into: destination)
                }
            }
            guard try await attempt(node.item.name, { try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false) }) else {
                skip(node)
                return false
            }
            let complete = try await copyChildren(of: node, into: destination)
            if let source = node.resource.localURL {
                // Folder metadata last: permissions could otherwise block writing its contents.
                _ = copyfile(source.path(percentEncoded: false), destination.path(percentEncoded: false), nil,
                             copyfile_flags_t(COPYFILE_METADATA | COPYFILE_NOFOLLOW))
            }
            return complete
        }

        if let existing = Self.destinationInfo(destination) {
            guard try await resolveConflict(node, destination, existing) else {
                skip(node)
                return false
            }
            guard try await attempt(node.item.name, { try FileManager.default.removeItem(at: destination) }) else {
                skip(node)
                return false
            }
        }
        let done = try await attempt(node.item.name) { try await self.copyFile(node, to: destination) }
        if done { completed(node) } else { skip(node) }
        return done
    }

    private func copyChildren(of node: TransferNode, into destination: URL) async throws -> Bool {
        var complete = true
        for child in node.children {
            let ok = try await copy(child, to: destination.appending(path: child.item.name))
            complete = complete && ok
        }
        return complete
    }

    private func copyFile(_ node: TransferNode, to destination: URL) async throws {
        let source: URL
        if let local = node.resource.localURL {
            source = local
        } else if let provider = node.resource.provider as? any ExtractingProvider {
            source = try await extract(node, from: provider)
        } else {
            throw FileSystemError.unsupported("\(node.item.name) can't be copied from here")
        }
        // An extracted copy is only needed until it has been copied.
        defer { if node.resource.localURL == nil { try? FileManager.default.removeItem(at: source) } }
        let base = progress.doneBytes
        let status = FileCopier.copy(from: source, to: destination, cancel: cancelFlag) { [weak self] copied in
            guard let self else { return }
            self.progress.doneBytes = base + copied
            self.report(force: false)
        }
        progress.doneBytes = base
        if status != 0 {
            let code = errno
            try? FileManager.default.removeItem(at: destination)
            if cancelFlag.isSet { throw CancellationError() }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        if node.resource.localURL == nil, let modified = node.item.modified {
            try? FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: destination.path(percentEncoded: false))
        }
    }

    /// An archive entry as a temporary file, asking for the archive's password when the entry is
    /// encrypted (the archive remembers it, so that's once per archive).
    private func extract(_ node: TransferNode, from provider: any ExtractingProvider) async throws -> URL {
        var asked = false
        while true {
            do {
                return try await provider.extractToTemporaryFile(node.resource.path)
            } catch let error as FileSystemError {
                let wrong: Bool
                switch error {
                case .passwordRequired: wrong = asked
                case .wrongPassword: wrong = true
                default: throw error
                }
                guard let archive = provider as? ArchiveFileSystemProvider else { throw error }
                guard let password = await handlers.password(archive.displayName, wrong) else { throw CancellationError() }
                archive.currentPassword = password
                asked = true
            }
        }
    }

    // MARK: - Questions

    /// True: overwrite. False: skip. Throws on cancel.
    private func resolveConflict(_ node: TransferNode, _ destination: URL, _ existing: DestinationInfo) async throws -> Bool {
        let resolution: ConflictResolution
        if let conflictPolicy {
            resolution = conflictPolicy
        } else {
            let conflict = TransferConflict(source: node.item, destination: destination, destinationSize: existing.size,
                                            destinationModified: existing.modified, destinationIsDirectory: existing.isDirectory)
            let answer = await handlers.conflict(conflict)
            resolution = answer.0
            if answer.applyToAll, resolution != .cancel { conflictPolicy = resolution }
        }
        switch resolution {
        case .overwrite: return true
        case .skip: return false
        case .cancel: throw CancellationError()
        }
    }

    /// Runs `body`, asking what to do when it fails. False: skipped.
    private func attempt(_ name: String, _ body: () async throws -> Void) async throws -> Bool {
        while true {
            do {
                try await body()
                return true
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if skipAllErrors { return false }
                let answer = await handlers.error(name, error)
                switch answer.0 {
                case .retry: continue
                case .skip:
                    if answer.applyToAll { skipAllErrors = true }
                    return false
                case .cancel: throw CancellationError()
                }
            }
        }
    }

    private func handleError(_ name: String, _ error: any Error, retry: () async throws -> Bool) async throws -> Bool {
        if skipAllErrors { return false }
        let answer = await handlers.error(name, error)
        switch answer.0 {
        case .retry: return try await retry()
        case .skip:
            if answer.applyToAll { skipAllErrors = true }
            return false
        case .cancel: throw CancellationError()
        }
    }

    // MARK: - Bookkeeping

    private func completed(_ node: TransferNode) {
        progress.doneFiles += fileCount(node)
        progress.doneBytes += node.bytes
        report(force: false)
    }

    private func skip(_ node: TransferNode) {
        result.skipped += 1
        completed(node)
    }

    private func fileCount(_ node: TransferNode) -> Int {
        node.isFolder ? node.children.reduce(0) { $0 + fileCount($1) } : 1
    }

    private func report(force: Bool) {
        let now = ContinuousClock.now
        guard force || now - lastReport >= .milliseconds(50) else { return }
        lastReport = now
        handlers.progress(progress)
    }

    private func checkCancelled() throws {
        if cancelFlag.isSet || Task.isCancelled { throw CancellationError() }
    }

    private func exists(_ url: URL) -> Bool { Self.destinationInfo(url) != nil }

    struct DestinationInfo {
        var isDirectory: Bool
        var size: Int64?
        var modified: Date?
    }

    /// `lstat`: a symlink at the destination is replaced, never followed.
    static func destinationInfo(_ url: URL) -> DestinationInfo? {
        var info = stat()
        guard lstat(url.path(percentEncoded: false), &info) == 0 else { return nil }
        let isDirectory = info.st_mode & S_IFMT == S_IFDIR
        return DestinationInfo(isDirectory: isDirectory, size: isDirectory ? nil : Int64(info.st_size),
                               modified: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)))
    }
}

/// `copyfile(3)` for one file or symlink: clone when possible, data plus metadata otherwise,
/// with byte progress and cancellation.
enum FileCopier {
    private final class Context {
        let cancel: CancelFlag
        let onProgress: (Int64) -> Void
        init(cancel: CancelFlag, onProgress: @escaping (Int64) -> Void) {
            self.cancel = cancel
            self.onProgress = onProgress
        }
    }

    /// Returns copyfile's status (0 on success; errno set otherwise).
    static func copy(from source: URL, to destination: URL, cancel: CancelFlag, onProgress: @escaping (Int64) -> Void) -> Int32 {
        guard let state = copyfile_state_alloc() else { return -1 }
        defer { copyfile_state_free(state) }
        let context = Context(cancel: cancel, onProgress: onProgress)
        let callback: copyfile_callback_t = { what, stage, state, _, _, context in
            guard let context else { return COPYFILE_CONTINUE }
            let ctx = Unmanaged<Context>.fromOpaque(context).takeUnretainedValue()
            if ctx.cancel.isSet { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                ctx.onProgress(Int64(copied))
            }
            return COPYFILE_CONTINUE
        }
        return withExtendedLifetime(context) {
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
            copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())
            // CLONE falls back to a full copy; it implies data, metadata, EXCL and NOFOLLOW_SRC.
            return copyfile(source.path(percentEncoded: false), destination.path(percentEncoded: false), state,
                            copyfile_flags_t(COPYFILE_CLONE | COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW_SRC))
        }
    }
}
