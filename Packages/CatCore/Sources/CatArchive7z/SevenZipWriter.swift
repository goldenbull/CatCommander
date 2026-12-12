import CatCore
import Foundation
import PLzmaSDK

/// Creates 7z archives (LZMA2) with PLzmaSDK. PLzma compresses in one call, so Cancel aborts
/// the encoder from a watcher thread: its progress callback runs with the encoder's lock held.
extension SevenZipPlugin: ArchiveFormatWriter {
    public var title: String { "7-Zip" }
    public var archiveExtension: String { "7z" }

    public func write(_ items: [ArchiveWriteItem], to destination: URL, monitor: ArchiveWriteMonitor) throws {
        let progress = SevenZipProgress(monitor: monitor, items: items)
        let path = destination.path(percentEncoded: false)
        try SevenZipReader.mapErrors(destination) {
            let encoder = try Encoder(stream: try OutStream(path: Path(path)), fileType: .sevenZ, method: .LZMA2,
                                      delegate: progress)
            try encoder.setShouldStoreModificationTime(true)
            // Folders come along with their contents. PLzma stores files only: empty folders are
            // left out, and a symlink is stored as a copy of the file it points to.
            let files = items.filter { $0.kind != .directory }
            guard !files.isEmpty else {
                throw FileSystemError.unsupported("7z archives can't hold empty folders; nothing to compress")
            }
            for item in files {
                try encoder.add(path: Path(item.url.path(percentEncoded: false)), mode: .default,
                                archivePath: Path(item.archivePath))
            }

            let watcher = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
            watcher.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
            watcher.setEventHandler {
                if monitor.isCancelled {
                    try? encoder.abort()
                    watcher.cancel()
                }
            }
            watcher.resume()
            defer { watcher.cancel() }

            let opened = try encoder.open()
            let compressed = opened ? try encoder.compress() : false
            if monitor.isCancelled { throw CancellationError() }
            guard opened, compressed else { throw FileSystemError.failed("Cannot create \(destination.lastPathComponent)") }
        }
    }
}

/// Maps PLzma's overall fraction and current path onto the monitor.
private final class SevenZipProgress: EncoderDelegate, @unchecked Sendable {
    let monitor: ArchiveWriteMonitor
    /// Files in order; a new path means the ones before it are done.
    private let fileIndex: [String: Int]
    private var current: String?

    init(monitor: ArchiveWriteMonitor, items: [ArchiveWriteItem]) {
        self.monitor = monitor
        var index: [String: Int] = [:]
        for item in items where item.kind != .directory { index[item.archivePath] = index.count }
        fileIndex = index
    }

    func encoder(encoder: Encoder, path: String, progress: Double) {
        let done = progress >= 1 ? fileIndex.count : fileIndex[path]
        monitor.setFraction(progress, doneFiles: done,
                            currentName: path.isEmpty ? nil : String(path.split(separator: "/").last ?? Substring(path)))
    }
}
