import Foundation

/// A container format that can also create archives (zip, 7z). A format plugin that conforms is
/// offered by Compress once registered: `registry.register(ZipPlugin())`.
public protocol ArchiveFormatWriter: Sendable {
    var id: String { get }
    /// Shown in the Compress dialog's format menu ("Zip", "7-Zip").
    var title: String { get }
    /// Extension of the archives it writes, lowercased, without the dot.
    var archiveExtension: String { get }
    /// Writes `items` (in order: every folder before its contents) to a new file at `destination`.
    /// Must call `monitor.checkCancelled()` often and report written bytes; throws
    /// `CancellationError` once cancelled. A half-written file is removed by the caller.
    func write(_ items: [ArchiveWriteItem], to destination: URL, monitor: ArchiveWriteMonitor) throws
}

/// One file, folder or symlink on the local disk and the path it gets inside the archive.
public struct ArchiveWriteItem: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case file
        case directory
        case symlink
    }

    public let url: URL
    /// Relative, "/"-separated, no leading or trailing slash: "docs/readme.txt".
    public let archivePath: String
    public let kind: Kind
    /// File size; 0 for folders and symlinks.
    public let size: Int64
    public let modified: Date
    public let permissions: UInt16

    public init(url: URL, archivePath: String, kind: Kind, size: Int64 = 0, modified: Date = Date(), permissions: UInt16 = 0o644) {
        self.url = url
        self.archivePath = archivePath
        self.kind = kind
        self.size = size
        self.modified = modified
        self.permissions = permissions
    }
}

/// Progress and cancellation for an archive being written; safe to use from any thread.
public final class ArchiveWriteMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var progress: TransferProgress
    private var cancelled = false
    private var lastReport = ContinuousClock.now - .seconds(1)
    private let report: @Sendable (TransferProgress) -> Void

    public init(totalFiles: Int, totalBytes: Int64, report: @escaping @Sendable (TransferProgress) -> Void = { _ in }) {
        progress = TransferProgress(totalBytes: totalBytes, totalFiles: totalFiles)
        self.report = report
    }

    public func cancel() { lock.withLock { cancelled = true } }

    public var isCancelled: Bool { lock.withLock { cancelled } }

    public func checkCancelled() throws {
        if isCancelled { throw CancellationError() }
    }

    /// `item` is being written now.
    public func begin(_ item: ArchiveWriteItem) {
        update { $0.currentName = item.url.lastPathComponent }
    }

    /// `count` more bytes of the current file were read.
    public func wrote(bytes count: Int) {
        update { $0.doneBytes += Int64(count) }
    }

    /// The current item is complete.
    public func finished(_ item: ArchiveWriteItem) {
        update { if item.kind != .directory { $0.doneFiles += 1 } }
    }

    /// For writers that only know how far along they are overall (0...1).
    public func setFraction(_ fraction: Double, doneFiles: Int? = nil, currentName: String? = nil) {
        update { progress in
            progress.doneBytes = Int64(Double(progress.totalBytes) * min(max(fraction, 0), 1))
            if let doneFiles { progress.doneFiles = min(doneFiles, progress.totalFiles) }
            if let currentName { progress.currentName = currentName }
        }
    }

    /// Reports the final state.
    func flush() {
        let snapshot = lock.withLock { progress }
        report(snapshot)
    }

    private func update(_ change: (inout TransferProgress) -> Void) {
        let snapshot: TransferProgress? = lock.withLock {
            change(&progress)
            let now = ContinuousClock.now
            guard now - lastReport >= .milliseconds(50) else { return nil }
            lastReport = now
            return progress
        }
        if let snapshot { report(snapshot) }
    }
}
