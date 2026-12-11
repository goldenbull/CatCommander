import CatCore
import Foundation
import ZIPFoundation

/// Zip and zip-based package formats, read with ZIPFoundation.
///
/// ZIPFoundation can't decrypt, so encrypted entries are listed (marked encrypted) but can't be
/// extracted. Office documents (docx, xlsx, ...) are zips too but deliberately not claimed: Enter
/// should open them in their app.
public struct ZipPlugin: ContainerFormatPlugin {
    public let id = "zip"
    public let fileExtensions = ["zip", "jar", "war", "ear", "apk", "ipa", "nupkg", "vsix", "whl", "xpi"]

    public init() {}

    public func canOpen(header: Data) -> Bool {
        // Local file header, empty archive (end of central directory), or spanned marker.
        let signatures: [[UInt8]] = [[0x50, 0x4B, 0x03, 0x04], [0x50, 0x4B, 0x05, 0x06], [0x50, 0x4B, 0x07, 0x08]]
        return signatures.contains { header.starts(with: $0) }
    }

    public func open(_ file: URL, password: String?) throws -> any ArchiveReader {
        do {
            return try ZipReader(archive: Archive(url: file, accessMode: .read),
                                 records: ZipCentralDirectory.records(of: file))
        } catch {
            throw FileSystemError.failed("Cannot read zip \(file.lastPathComponent): \(error.localizedDescription)")
        }
    }
}

final class ZipReader: ArchiveReader, @unchecked Sendable {
    private let archive: Archive
    /// Entries in central-directory order; `ArchiveEntry.index` points into this.
    private let zipEntries: [Entry]
    /// Our own reading of the central directory, parallel to `zipEntries` (empty if it disagrees).
    private let records: [ZipCentralDirectory.Record]

    init(archive: Archive, records: [ZipCentralDirectory.Record]?) {
        let entries = Array(archive)
        self.archive = archive
        self.zipEntries = entries
        self.records = records.flatMap { $0.count == entries.count ? $0 : nil } ?? []
    }

    private func isEncrypted(_ index: Int) -> Bool {
        records.indices.contains(index) && records[index].isEncrypted
    }

    func entries() throws -> [ArchiveEntry] {
        zipEntries.enumerated().map { index, entry in
            let attributes = entry.fileAttributes
            return ArchiveEntry(
                path: entry.path,
                isDirectory: entry.type == .directory,
                isSymlink: entry.type == .symlink,
                size: Int64(entry.uncompressedSize),
                packedSize: Int64(entry.compressedSize),
                // ZIPFoundation reads DOS times as UTC; zip tools write local time.
                modified: records.indices.contains(index) ? records[index].modified : attributes[.modificationDate] as? Date,
                posixPermissions: (attributes[.posixPermissions] as? NSNumber).map { UInt16(truncatingIfNeeded: $0.intValue & 0o777) },
                isEncrypted: isEncrypted(index),
                index: index
            )
        }
    }

    func extract(_ entry: ArchiveEntry, to destination: URL, password: String?) throws {
        let zipEntry = zipEntries[entry.index]
        if isEncrypted(entry.index) {
            throw FileSystemError.unsupported("\(VirtualPath.lastComponent(entry.path)) is encrypted; encrypted zip entries aren't supported yet")
        }
        do {
            _ = try archive.extract(zipEntry, to: destination)
        } catch {
            throw FileSystemError.failed("Cannot extract \(entry.path): \(error.localizedDescription)")
        }
    }
}

/// Reads what we need from every central-directory record, in archive order. ZIPFoundation
/// parses these too but keeps the encryption flag internal and reads DOS times as UTC.
enum ZipCentralDirectory {
    struct Record {
        /// General purpose bit 0: ZipCrypto or AES.
        var isEncrypted: Bool
        var modified: Date?
    }

    static func records(of file: URL) -> [Record]? {
        guard let data = try? Data(contentsOf: file, options: .alwaysMapped), data.count >= 22 else { return nil }
        // End of central directory: last 22 bytes plus up to 64 KB of comment.
        let searchStart = max(0, data.count - 22 - 0xFFFF)
        guard let eocd = stride(from: data.count - 22, through: searchStart, by: -1)
            .first(where: { data.uint32(at: $0) == 0x0605_4B50 }) else { return nil }
        var count = Int(data.uint16(at: eocd + 10))
        var offset = Int(data.uint32(at: eocd + 16))
        // ZIP64: the locator sits right before the classic record.
        if (count == 0xFFFF || offset == 0xFFFF_FFFF), eocd >= 20, data.uint32(at: eocd - 20) == 0x0706_4B50 {
            let record = Int(data.uint64(at: eocd - 12))
            guard record + 56 <= data.count, data.uint32(at: record) == 0x0606_4B50 else { return nil }
            count = Int(data.uint64(at: record + 32))
            offset = Int(data.uint64(at: record + 48))
        }
        var records: [Record] = []
        records.reserveCapacity(count)
        var position = offset
        for _ in 0..<count {
            guard position + 46 <= data.count, data.uint32(at: position) == 0x0201_4B50 else { return nil }
            let nameLength = Int(data.uint16(at: position + 28))
            let extraLength = Int(data.uint16(at: position + 30))
            let commentLength = Int(data.uint16(at: position + 32))
            let extraStart = position + 46 + nameLength
            guard extraStart + extraLength <= data.count else { return nil }
            let modified = unixModificationTime(data, from: extraStart, length: extraLength)
                ?? dosDate(date: data.uint16(at: position + 14), time: data.uint16(at: position + 12))
            records.append(Record(isEncrypted: data.uint16(at: position + 8) & 1 != 0, modified: modified))
            position = extraStart + extraLength + commentLength
        }
        return records
    }

    /// Extended timestamp extra field (0x5455, "UT"): UTC seconds, when the writer added one.
    private static func unixModificationTime(_ data: Data, from start: Int, length: Int) -> Date? {
        var position = start
        while position + 4 <= start + length {
            let id = data.uint16(at: position)
            let size = Int(data.uint16(at: position + 2))
            if id == 0x5455, size >= 5, data[data.startIndex + position + 4] & 1 != 0 {
                return Date(timeIntervalSince1970: TimeInterval(Int32(bitPattern: data.uint32(at: position + 5))))
            }
            position += 4 + size
        }
        return nil
    }

    /// MS-DOS date and time fields, which hold local time.
    private static func dosDate(date: UInt16, time: UInt16) -> Date? {
        var components = DateComponents()
        components.year = 1980 + Int(date >> 9)
        components.month = Int((date >> 5) & 0xF)
        components.day = Int(date & 0x1F)
        components.hour = Int(time >> 11)
        components.minute = Int((time >> 5) & 0x3F)
        components.second = Int(time & 0x1F) * 2
        return Calendar.current.date(from: components)
    }
}

private extension Data {
    func uint16(at offset: Int) -> UInt16 {
        UInt16(self[startIndex + offset]) | UInt16(self[startIndex + offset + 1]) << 8
    }

    func uint32(at offset: Int) -> UInt32 {
        UInt32(uint16(at: offset)) | UInt32(uint16(at: offset + 2)) << 16
    }

    func uint64(at offset: Int) -> UInt64 {
        UInt64(uint32(at: offset)) | UInt64(uint32(at: offset + 4)) << 32
    }
}
