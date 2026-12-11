import CatArchive7z
import CatArchiveZip
import CatCore
import Foundation
import PLzmaSDK
import Testing
import ZIPFoundation

/// Builds small real archives in a temp folder.
final class ArchiveFixtures {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "catarchive-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// docs/readme.txt, docs/deep/b.txt, top.txt
    func sourceTree() throws -> URL {
        let source = root.appending(path: "src", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: source.appending(path: "docs/deep"), withIntermediateDirectories: true)
        try "hello".write(to: source.appending(path: "docs/readme.txt"), atomically: true, encoding: .utf8)
        try "bee".write(to: source.appending(path: "docs/deep/b.txt"), atomically: true, encoding: .utf8)
        try "top".write(to: source.appending(path: "top.txt"), atomically: true, encoding: .utf8)
        return source
    }

    func zip() throws -> URL {
        let source = try sourceTree()
        let url = root.appending(path: "sample.zip")
        let archive = try Archive(url: url, accessMode: .create)
        for relative in ["docs/readme.txt", "docs/deep/b.txt", "top.txt"] {
            try archive.addEntry(with: relative, relativeTo: source)
        }
        return url
    }

    func sevenZ(password: String? = nil, encryptHeader: Bool = false) throws -> URL {
        let source = try sourceTree()
        let url = root.appending(path: "sample-\(UUID().uuidString.prefix(6)).7z")
        let encoder = try Encoder(stream: try OutStream(path: Path(url.path(percentEncoded: false))), fileType: .sevenZ, method: .LZMA2)
        if let password {
            try encoder.setPassword(password)
            try encoder.setShouldEncryptContent(true)
            try encoder.setShouldEncryptHeader(encryptHeader)
        }
        for relative in ["docs/readme.txt", "docs/deep/b.txt", "top.txt"] {
            try encoder.add(path: Path(source.appending(path: relative).path(percentEncoded: false)), mode: .default,
                            archivePath: Path(relative))
        }
        guard try encoder.open(), try encoder.compress() else { throw FileSystemError.failed("compress failed") }
        return url
    }
}

@Suite struct ArchivePluginTests {
    private func registry() -> ProviderRegistry {
        let registry = ProviderRegistry()
        registry.register(ZipPlugin())
        registry.register(SevenZipPlugin())
        return registry
    }

    private func enter(_ url: URL, _ registry: ProviderRegistry, password: String? = nil) async throws -> ResourceRef {
        let item = try registry.local.item(at: url.path(percentEncoded: false))
        #expect(registry.isContainer(item, in: registry.local))
        return try #require(try await registry.enterTarget(for: item, in: registry.local, password: password))
    }

    private func checkTree(_ root: ResourceRef) async throws {
        #expect(try await root.provider.list("/").map(\.name).sorted() == ["docs", "top.txt"])
        #expect(try await root.provider.list("/docs").map(\.name).sorted() == ["deep", "readme.txt"])
        let readme = try await root.provider.list("/docs").first { $0.name == "readme.txt" }
        #expect(readme?.size == 5)
        let extracted = try await (root.provider as! ArchiveFileSystemProvider).extractToTemporaryFile("/docs/readme.txt")
        #expect(try String(contentsOf: extracted, encoding: .utf8) == "hello")
    }

    @Test func zipBrowsesAndExtracts() async throws {
        let fixtures = try ArchiveFixtures()
        try await checkTree(try await enter(try fixtures.zip(), registry()))
    }

    /// Info-ZIP writes local DOS time plus a UTC extended timestamp; either way the result must
    /// match the file's real modification time (not be shifted by the time-zone offset).
    @Test func zipTimesAreNotShiftedByTimeZone() async throws {
        let fixtures = try ArchiveFixtures()
        let source = try fixtures.sourceTree()
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: source.appending(path: "top.txt").path(percentEncoded: false))
        let url = fixtures.root.appending(path: "info.zip")
        let zip = Process()
        zip.executableURL = URL(filePath: "/usr/bin/zip")
        zip.currentDirectoryURL = source
        zip.arguments = ["-q", "-X", url.path(percentEncoded: false), "top.txt"]
        try zip.run()
        zip.waitUntilExit()
        let root = try await enter(url, registry())
        let modified = try await root.provider.list("/").first?.modified
        #expect(abs((modified ?? .distantPast).timeIntervalSince(stamp)) <= 2)
    }

    @Test func sevenZipBrowsesAndExtracts() async throws {
        let fixtures = try ArchiveFixtures()
        try await checkTree(try await enter(try fixtures.sevenZ(), registry()))
    }

    @Test func sevenZipEncryptedContentNeedsPasswordToExtract() async throws {
        let fixtures = try ArchiveFixtures()
        let root = try await enter(try fixtures.sevenZ(password: "pw"), registry())
        let provider = root.provider as! ArchiveFileSystemProvider
        #expect(provider.hasEncryptedEntries)
        await #expect(throws: FileSystemError.self) {
            _ = try await provider.extractToTemporaryFile("/top.txt")
        }
        provider.currentPassword = "wrong"
        await #expect(throws: FileSystemError.self) {
            _ = try await provider.extractToTemporaryFile("/top.txt")
        }
        provider.currentPassword = "pw"
        let file = try await provider.extractToTemporaryFile("/top.txt")
        #expect(try String(contentsOf: file, encoding: .utf8) == "top")
    }

    @Test func sevenZipEncryptedHeaderNeedsPasswordToOpen() async throws {
        let fixtures = try ArchiveFixtures()
        let url = try fixtures.sevenZ(password: "pw", encryptHeader: true)
        let registry = registry()
        let item = try registry.local.item(at: url.path(percentEncoded: false))
        await #expect(throws: FileSystemError.passwordRequired(url.path(percentEncoded: false))) {
            _ = try await registry.enterTarget(for: item, in: registry.local)
        }
        await #expect(throws: FileSystemError.wrongPassword(url.path(percentEncoded: false))) {
            _ = try await registry.enterTarget(for: item, in: registry.local, password: "nope")
        }
        try await checkTree(try await enter(url, registry, password: "pw"))
    }
}
