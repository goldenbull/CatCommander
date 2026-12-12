import CatCore
import Foundation
import ZIPFoundation

/// Creates zip archives (deflate) with ZIPFoundation, reading each file in chunks so progress
/// and Cancel work within large files.
extension ZipPlugin: ArchiveFormatWriter {
    public var title: String { "Zip" }
    public var archiveExtension: String { "zip" }

    public func write(_ items: [ArchiveWriteItem], to destination: URL, monitor: ArchiveWriteMonitor) throws {
        let archive: Archive
        do {
            archive = try Archive(url: destination, accessMode: .create)
        } catch {
            throw FileSystemError.failed("Cannot create \(destination.lastPathComponent): \(error.localizedDescription)")
        }
        for item in items {
            try monitor.checkCancelled()
            monitor.begin(item)
            do {
                try add(item, to: archive, monitor: monitor)
            } catch let error as CancellationError {
                throw error
            } catch {
                if monitor.isCancelled { throw CancellationError() }
                throw FileSystemError.failed("Cannot add \(item.archivePath): \(error.localizedDescription)")
            }
            monitor.finished(item)
        }
    }

    /// ZIPFoundation turns the date into DOS fields in UTC, but zip tools (and our reader) take
    /// DOS times as local time: shift by the local offset so the stored fields read as local.
    static func dosTime(_ date: Date) -> Date {
        date.addingTimeInterval(TimeInterval(TimeZone.current.secondsFromGMT(for: date)))
    }

    private func add(_ item: ArchiveWriteItem, to archive: Archive, monitor: ArchiveWriteMonitor) throws {
        switch item.kind {
        case .directory:
            try archive.addEntry(with: item.archivePath + "/", type: .directory, uncompressedSize: Int64(0),
                                 modificationDate: Self.dosTime(item.modified), permissions: item.permissions,
                                 provider: { _, _ in Data() })
        case .symlink:
            let target = try FileManager.default.destinationOfSymbolicLink(atPath: item.url.path(percentEncoded: false))
            let data = Data(target.utf8)
            try archive.addEntry(with: item.archivePath, type: .symlink, uncompressedSize: Int64(data.count),
                                 modificationDate: Self.dosTime(item.modified), permissions: item.permissions,
                                 provider: { _, _ in data })
        case .file:
            let handle = try FileHandle(forReadingFrom: item.url)
            defer { try? handle.close() }
            try archive.addEntry(with: item.archivePath, type: .file, uncompressedSize: item.size,
                                 modificationDate: Self.dosTime(item.modified), permissions: item.permissions,
                                 compressionMethod: item.size > 0 ? .deflate : .none,
                                 bufferSize: 256 * 1024,
                                 provider: { _, size in
                                     try monitor.checkCancelled()
                                     let data = try handle.read(upToCount: size) ?? Data()
                                     monitor.wrote(bytes: data.count)
                                     return data
                                 })
        }
    }
}
