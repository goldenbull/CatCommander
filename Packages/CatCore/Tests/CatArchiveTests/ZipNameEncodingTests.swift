@testable import CatArchiveZip
import CatCore
import Foundation
import Testing
import ZIPFoundation

/// Zips whose names aren't flagged UTF-8, as Windows tools write them.
struct ZipNameEncodingTests {
    private static let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    private static let gbkFolder = Data([0xBD, 0xD3, 0xC8, 0xEB, 0xD6, 0xB8, 0xC4, 0xCF]) // 接入指南

    private func record(_ raw: Data, utf8: Bool = false, unicodePath: String? = nil) -> ZipCentralDirectory.Record {
        ZipCentralDirectory.Record(isEncrypted: false, modified: nil, rawName: raw, nameIsUTF8: utf8, unicodePath: unicodePath)
    }

    @Test func gbkNamesDecodeWithTheChineseCodePage() {
        let names = ZipNames.decode([record(Self.gbkFolder + Data("/a.txt".utf8)), record(Data("plain.txt".utf8))],
                                    preferredLanguages: ["zh-Hans-CN"])
        #expect(names == ["接入指南/a.txt", "plain.txt"])
    }

    @Test func undeclaredUTF8WinsOverTheCodePage() {
        let names = ZipNames.decode([record(Data("接入指南/a.txt".utf8))], preferredLanguages: ["zh-Hans-CN"])
        #expect(names == ["接入指南/a.txt"])
    }

    @Test func withoutAMatchingLanguageFallsBackToCP437() {
        let names = ZipNames.decode([record(Data([0x63, 0x61, 0x66, 0x82]))], preferredLanguages: ["en-US"])
        #expect(names == ["café"])
    }

    @Test func flagsAndUnicodePathTakePrecedence() {
        let names = ZipNames.decode([record(Data("ü.txt".utf8), utf8: true), record(Self.gbkFolder, unicodePath: "接入指南")],
                                    preferredLanguages: ["en-US"])
        #expect(names == ["ü.txt", "接入指南"])
    }

    @Test func unicodePathFieldIsCheckedAgainstTheStoredName() {
        var field = Data([1])
        withUnsafeBytes(of: Self.gbkFolder.crc32(checksum: 0).littleEndian) { field.append(contentsOf: $0) }
        field.append(Data("接入指南".utf8))
        #expect(ZipCentralDirectory.unicodePath(field, rawName: Self.gbkFolder) == "接入指南")
        #expect(ZipCentralDirectory.unicodePath(field, rawName: Data("renamed".utf8)) == nil)
    }

    /// A real archive with GBK names plus Info-ZIP Unicode Path fields, read end to end.
    @Test func archiveWithUnicodePathFieldsListsAndExtracts() async throws {
        let fixtures = try ArchiveFixtures()
        let name = "接入指南/证券行情.txt"
        let url = fixtures.root.appending(path: "gbk.zip")
        try RawZip.write([(name.data(using: Self.gb18030)!, Data("hi".utf8), name)], to: url)

        let registry = ProviderRegistry()
        registry.register(ZipPlugin())
        let item = try registry.local.item(at: url.path(percentEncoded: false))
        let root = try #require(try await registry.enterTarget(for: item, in: registry.local, password: nil))
        #expect(try await root.provider.list("/").map(\.name) == ["接入指南"])
        let file = try #require(try await root.provider.list("/接入指南").first)
        #expect(file.name == "证券行情.txt")
        let extracted = try await (root.provider as! ArchiveFileSystemProvider).extractToTemporaryFile(file.path)
        #expect(try String(contentsOf: extracted, encoding: .utf8) == "hi")
    }
}

/// Writes a stored (uncompressed) zip with exact name bytes, no UTF-8 flag, and optionally an
/// Info-ZIP Unicode Path field - what ZIPFoundation itself can't produce.
enum RawZip {
    static func write(_ entries: [(rawName: Data, content: Data, unicodePath: String?)], to url: URL) throws {
        var out = Data(), central = Data()
        func u16(_ v: Int, _ d: inout Data) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        func u32(_ v: UInt32, _ d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        for entry in entries {
            var extra = Data()
            if let unicodePath = entry.unicodePath {
                let utf8 = Data(unicodePath.utf8)
                u16(0x7075, &extra); u16(5 + utf8.count, &extra)
                extra.append(1); u32(entry.rawName.crc32(checksum: 0), &extra); extra.append(utf8)
            }
            let crc = entry.content.crc32(checksum: 0)
            let offset = UInt32(out.count)
            // Local header: version 20, no flags, stored, DOS time 0, 2020-01-01.
            u32(0x0403_4B50, &out); u16(20, &out); u16(0, &out); u16(0, &out); u16(0, &out); u16(0x5021, &out)
            u32(crc, &out); u32(UInt32(entry.content.count), &out); u32(UInt32(entry.content.count), &out)
            u16(entry.rawName.count, &out); u16(extra.count, &out)
            out.append(entry.rawName); out.append(extra); out.append(entry.content)
            // Central directory record, made by MS-DOS (0) like Windows tools.
            u32(0x0201_4B50, &central); u16(20, &central); u16(20, &central); u16(0, &central); u16(0, &central)
            u16(0, &central); u16(0x5021, &central); u32(crc, &central)
            u32(UInt32(entry.content.count), &central); u32(UInt32(entry.content.count), &central)
            u16(entry.rawName.count, &central); u16(extra.count, &central); u16(0, &central)
            u16(0, &central); u16(0, &central); u32(0, &central); u32(offset, &central)
            central.append(entry.rawName); central.append(extra)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        u32(0x0605_4B50, &out); u16(0, &out); u16(0, &out); u16(entries.count, &out); u16(entries.count, &out)
        u32(UInt32(central.count), &out); u32(centralOffset, &out); u16(0, &out)
        try out.write(to: url)
    }
}
