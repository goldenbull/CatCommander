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
    /// Entry names, parallel to `zipEntries`.
    private let names: [String]

    init(archive: Archive, records: [ZipCentralDirectory.Record]?) {
        let entries = Array(archive)
        self.archive = archive
        self.zipEntries = entries
        self.records = records.flatMap { $0.count == entries.count ? $0 : nil } ?? []
        // ZIPFoundation reads every name without the UTF-8 flag as CP437, which garbles the GBK,
        // Shift-JIS, ... names that Windows zip tools write.
        self.names = self.records.isEmpty ? entries.map(\.path) : ZipNames.decode(self.records)
    }

    private func isEncrypted(_ index: Int) -> Bool {
        records.indices.contains(index) && records[index].isEncrypted
    }

    func entries() throws -> [ArchiveEntry] {
        zipEntries.enumerated().map { index, entry in
            let attributes = entry.fileAttributes
            return ArchiveEntry(
                path: names[index],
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
        /// The stored name bytes, in whatever encoding the writer used.
        var rawName: Data
        /// General purpose bit 11: `rawName` is UTF-8.
        var nameIsUTF8: Bool
        /// Info-ZIP Unicode Path extra field (0x7075), when it still matches `rawName`.
        var unicodePath: String?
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
            let flags = data.uint16(at: position + 8)
            let rawName = Data(data[(data.startIndex + position + 46)..<(data.startIndex + extraStart)])
            let fields = extraFields(data, from: extraStart, length: extraLength)
            let modified = fields[0x5455].flatMap(unixModificationTime)
                ?? dosDate(date: data.uint16(at: position + 14), time: data.uint16(at: position + 12))
            records.append(Record(isEncrypted: flags & 1 != 0, modified: modified, rawName: rawName,
                                  nameIsUTF8: flags & 0x800 != 0,
                                  unicodePath: fields[0x7075].flatMap { unicodePath($0, rawName: rawName) }))
            position = extraStart + extraLength + commentLength
        }
        return records
    }

    /// Extra-field payloads by header ID (the first of each).
    private static func extraFields(_ data: Data, from start: Int, length: Int) -> [UInt16: Data] {
        var fields: [UInt16: Data] = [:]
        var position = start
        while position + 4 <= start + length {
            let id = data.uint16(at: position)
            let size = Int(data.uint16(at: position + 2))
            guard position + 4 + size <= start + length else { break }
            if fields[id] == nil {
                fields[id] = Data(data[(data.startIndex + position + 4)..<(data.startIndex + position + 4 + size)])
            }
            position += 4 + size
        }
        return fields
    }

    /// Extended timestamp (0x5455, "UT"): UTC seconds, when the writer added one.
    private static func unixModificationTime(_ field: Data) -> Date? {
        guard field.count >= 5, field[field.startIndex] & 1 != 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(Int32(bitPattern: field.uint32(at: 1))))
    }

    /// Info-ZIP Unicode Path (0x7075): version 1, CRC-32 of the stored name, UTF-8 name. A CRC
    /// mismatch means the name was changed by a tool that didn't update this field: ignore it.
    static func unicodePath(_ field: Data, rawName: Data) -> String? {
        guard field.count > 5, field[field.startIndex] == 1,
              field.uint32(at: 1) == rawName.crc32(checksum: 0) else { return nil }
        return String(data: field.dropFirst(5), encoding: .utf8)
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

/// Zip names carry no encoding unless the UTF-8 flag (or a Unicode Path field) says so. Tools
/// on Windows write the system code page (GBK on Chinese Windows, Shift-JIS on Japanese, ...),
/// macOS and Linux tools mostly write UTF-8 without the flag, and the spec's default is CP437.
enum ZipNames {
    static func decode(_ records: [ZipCentralDirectory.Record],
                       preferredLanguages: [String] = Locale.preferredLanguages) -> [String] {
        let undeclared = records.filter { !$0.nameIsUTF8 && $0.unicodePath == nil }.map(\.rawName)
        let legacy = legacyEncoding(for: undeclared, preferredLanguages: preferredLanguages)
        return records.map { record in
            if let unicodePath = record.unicodePath { return unicodePath }
            if record.nameIsUTF8 { return String(decoding: record.rawName, as: UTF8.self) }
            return String(data: record.rawName, encoding: legacy) ?? String(decoding: record.rawName, as: UTF8.self)
        }
    }

    /// One encoding for all undeclared names of an archive: UTF-8 if they all are valid UTF-8,
    /// else the first code page of the user's languages that decodes them all, else CP437
    /// (which decodes anything).
    static func legacyEncoding(for names: [Data], preferredLanguages: [String]) -> String.Encoding {
        let candidates = [.utf8] + preferredLanguages.compactMap(codePage(for:)) + [codePage437]
        return candidates.first { encoding in names.allSatisfy { String(data: $0, encoding: encoding) != nil } }
            ?? codePage437
    }

    static let codePage437 = encoding(.dosLatinUS)

    /// The code page Windows uses for `language` (a BCP 47 tag such as "zh-Hans-CN").
    static func codePage(for language: String) -> String.Encoding? {
        let tag = language.lowercased()
        if tag.hasPrefix("zh-hant") || tag.hasPrefix("zh-tw") || tag.hasPrefix("zh-hk") || tag.hasPrefix("zh-mo") {
            return encoding(.dosChineseTrad)
        }
        switch tag.split(separator: "-").first ?? "" {
        case "zh": return encoding(.GB_18030_2000)
        case "ja": return encoding(.dosJapanese)
        case "ko": return encoding(.dosKorean)
        case "ru", "uk", "be", "bg", "sr", "mk": return encoding(.dosRussian)
        case "el": return encoding(.dosGreek)
        case "tr": return encoding(.dosTurkish)
        default: return nil
        }
    }

    private static func encoding(_ encoding: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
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
