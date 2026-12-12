import CatArchive7z
import CatArchiveZip
import CatCore
import Foundation
import Testing

/// Compress with the real writers, then open and extract the result the way the app does
/// (registry + FileTransfer copy out of the archive).
@Suite struct ArchiveWriterTests {
    private func registry() -> ProviderRegistry {
        let registry = ProviderRegistry()
        registry.register(ZipPlugin())
        registry.register(SevenZipPlugin())
        return registry
    }

    private var handlers: TransferHandlers {
        TransferHandlers(conflict: { _ in (.overwrite, false) }, error: { _, _ in (.cancel, false) }, progress: { _ in })
    }

    /// src/docs/{readme.txt, deep/b.txt, empty/}, src/top.txt, src/link -> top.txt
    private func sourceTree(_ fixtures: ArchiveFixtures) throws -> URL {
        let source = try fixtures.sourceTree()
        try FileManager.default.createDirectory(at: source.appending(path: "docs/empty"), withIntermediateDirectories: true)
        return source
    }

    /// PLzma stores files only, so 7z archives lose empty folders.
    private func roundTrip(_ formatID: String, keepsEmptyFolders: Bool) async throws {
        let fixtures = try ArchiveFixtures()
        let registry = registry()
        let format = try #require(registry.archiveWriters.first { $0.id == formatID })
        let source = try sourceTree(fixtures)
        let archive = fixtures.root.appending(path: "packed." + format.archiveExtension)
        let local = registry.local
        let result = try await ArchiveCompression(sources: [local.ref(source.appending(path: "docs")), local.ref(source.appending(path: "top.txt"))],
                                                  destination: archive, format: format)
            .run(handlers: handlers)
        #expect(result.completed.count == 2 && !result.cancelled)
        let written = try FileManager.default.attributesOfItem(atPath: archive.path(percentEncoded: false))[.modificationDate] as? Date
        #expect(written.map { abs($0.timeIntervalSinceNow) < 60 } == true)

        let item = try local.item(at: archive.path(percentEncoded: false))
        #expect(registry.isContainer(item, in: local))
        let root = try #require(try await registry.enterTarget(for: item, in: local))
        #expect(try await root.provider.list("/").map(\.name).sorted() == ["docs", "top.txt"])
        #expect(try await root.provider.list("/docs").map(\.name).sorted()
                == (keepsEmptyFolders ? ["deep", "empty", "readme.txt"] : ["deep", "readme.txt"]))

        // Extract next to the archive: several top-level items, so into "packed/".
        let items = try await root.provider.list("/")
        let target = ArchiveExtraction.target(forArchiveNamed: archive.lastPathComponent, topLevelCount: items.count, in: fixtures.root)
        let extracted = try await FileTransfer(kind: .copy, sources: items.map { ResourceRef(root.provider, $0.path) }, target: target)
            .run(handlers: handlers)
        #expect(extracted.skipped == 0 && extracted.completed.count == 2)
        let out = fixtures.root.appending(path: "packed")
        #expect(try String(contentsOf: out.appending(path: "docs/readme.txt"), encoding: .utf8) == "hello")
        #expect(try String(contentsOf: out.appending(path: "docs/deep/b.txt"), encoding: .utf8) == "bee")
        #expect(try String(contentsOf: out.appending(path: "top.txt"), encoding: .utf8) == "top")
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: out.appending(path: "docs/empty").path(percentEncoded: false), isDirectory: &isDirectory)
                == keepsEmptyFolders)
    }

    @Test func zipRoundTripsNestedFolders() async throws {
        try await roundTrip("zip", keepsEmptyFolders: true)
    }

    @Test func sevenZipRoundTripsNestedFolders() async throws {
        try await roundTrip("7z", keepsEmptyFolders: false)
    }

    @Test func zipKeepsSymlinksAndModificationTimes() async throws {
        let fixtures = try ArchiveFixtures()
        let registry = registry()
        let source = try sourceTree(fixtures)
        let date = Date(timeIntervalSince1970: 1_600_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: source.appending(path: "top.txt").path(percentEncoded: false))
        try FileManager.default.createSymbolicLink(atPath: source.appending(path: "link").path(percentEncoded: false), withDestinationPath: "top.txt")
        let archive = fixtures.root.appending(path: "src.zip")
        _ = try await ArchiveCompression(sources: [registry.local.ref(source)], destination: archive, format: ZipPlugin())
            .run(handlers: handlers)
        let root = try #require(try await registry.enterTarget(for: try registry.local.item(at: archive.path(percentEncoded: false)), in: registry.local))
        let top = try #require(try await root.provider.list("/src").first { $0.name == "top.txt" })
        #expect(top.modified.map { abs($0.timeIntervalSince(date)) <= 2 } == true)
        #expect(try await root.provider.list("/src").first { $0.name == "link" }?.kind == .symlink)
    }

    @Test func singleFolderArchiveExtractsWithoutAnExtraFolder() async throws {
        let fixtures = try ArchiveFixtures()
        let registry = registry()
        let source = try sourceTree(fixtures)
        let archive = fixtures.root.appending(path: "src.7z")
        _ = try await ArchiveCompression(sources: [registry.local.ref(source)], destination: archive, format: SevenZipPlugin())
            .run(handlers: handlers)
        let root = try #require(try await registry.enterTarget(for: try registry.local.item(at: archive.path(percentEncoded: false)), in: registry.local))
        let items = try await root.provider.list("/")
        #expect(items.map(\.name) == ["src"])
        let out = fixtures.root.appending(path: "out", directoryHint: .isDirectory)
        let target = ArchiveExtraction.target(forArchiveNamed: "src.7z", topLevelCount: items.count, in: out)
        _ = try await FileTransfer(kind: .copy, sources: items.map { ResourceRef(root.provider, $0.path) }, target: target)
            .run(handlers: handlers)
        #expect(try String(contentsOf: out.appending(path: "src/docs/deep/b.txt"), encoding: .utf8) == "bee")
    }

    @Test(arguments: ["zip", "7z"])
    func writersStopWhenCancelled(formatID: String) throws {
        let fixtures = try ArchiveFixtures()
        let format = try #require(registry().archiveWriters.first { $0.id == formatID })
        let file = fixtures.root.appending(path: "big.bin")
        try Data(repeating: 7, count: 4 << 20).write(to: file)
        let monitor = ArchiveWriteMonitor(totalFiles: 1, totalBytes: 4 << 20)
        monitor.cancel()
        #expect(throws: CancellationError.self) {
            try format.write([ArchiveWriteItem(url: file, archivePath: "big.bin", kind: .file, size: 4 << 20)],
                             to: fixtures.root.appending(path: "out." + format.archiveExtension), monitor: monitor)
        }
    }
}
