import Foundation
import Testing
@testable import CatCore

/// Writes a text file listing the items it was given, one "kind path size" line each.
private struct ListingWriter: ArchiveFormatWriter {
    let id = "list"
    let title = "List"
    let archiveExtension = "lst"
    var failures = 0

    func write(_ items: [ArchiveWriteItem], to destination: URL, monitor: ArchiveWriteMonitor) throws {
        try "partial".write(to: destination, atomically: false, encoding: .utf8)
        if failures > 0 { throw FileSystemError.failed("disk full") }
        var lines: [String] = []
        for item in items {
            try monitor.checkCancelled()
            monitor.begin(item)
            monitor.wrote(bytes: Int(item.size))
            monitor.finished(item)
            lines.append("\(item.kind) \(item.archivePath) \(item.size)")
        }
        try lines.joined(separator: "\n").write(to: destination, atomically: false, encoding: .utf8)
    }
}

/// Cancels from inside the write, as the progress sheet's Cancel would.
private struct CancellingWriter: ArchiveFormatWriter {
    let id = "cancel"
    let title = "Cancel"
    let archiveExtension = "zip"

    func write(_ items: [ArchiveWriteItem], to destination: URL, monitor: ArchiveWriteMonitor) throws {
        try "partial".write(to: destination, atomically: false, encoding: .utf8)
        monitor.cancel()
        try monitor.checkCancelled()
    }
}

private final class Answers: @unchecked Sendable {
    var conflict: ConflictResolution = .overwrite
    var error: ErrorResolution = .skip
    var conflicts: [String] = []
    var errors: [String] = []
    var lastProgress = TransferProgress()

    var handlers: TransferHandlers {
        TransferHandlers(
            conflict: { conflict in
                self.conflicts.append(conflict.destination.lastPathComponent)
                return (self.conflict, false)
            },
            error: { name, _ in
                self.errors.append(name)
                return (self.error, false)
            },
            progress: { self.lastProgress = $0 })
    }
}

private func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
private func entries(in folder: String) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
}

struct ArchiveCompressionTests {
    @Test func suggestsTheItemOrFolderName() throws {
        let tree = try TempTree()
        try tree.file("work/report.pdf")
        try tree.file("work/notes.txt")
        try tree.directory("work/photos.d")
        let url = { (path: String) in URL(filePath: tree.path(path)) }
        #expect(ArchiveCompression.suggestedBaseName(for: [url("work/report.pdf")]) == "report")
        // A folder keeps its whole name, dots included.
        #expect(ArchiveCompression.suggestedBaseName(for: [url("work/photos.d")]) == "photos.d")
        #expect(ArchiveCompression.suggestedBaseName(for: [url("work/report.pdf"), url("work/notes.txt")]) == "work")
    }

    @Test func addsTheExtensionOnlyWhenMissing() throws {
        let writer = ListingWriter()
        #expect(ArchiveCompression.fileName("docs", format: writer) == "docs.lst")
        #expect(ArchiveCompression.fileName("docs.LST", format: writer) == "docs.LST")
        #expect(ArchiveCompression.fileName("docs.zip", format: writer) == "docs.zip.lst")

        let tree = try TempTree()
        try tree.directory("out")
        #expect(try ArchiveCompression.resolveDestination(typed: tree.path("out/a"), format: writer).lastPathComponent == "a.lst")
        #expect(throws: FileSystemError.self) { try ArchiveCompression.resolveDestination(typed: "relative.lst", format: writer) }
        #expect(throws: FileSystemError.self) { try ArchiveCompression.resolveDestination(typed: tree.path("missing/a"), format: writer) }
        #expect(throws: FileSystemError.self) { try ArchiveCompression.resolveDestination(typed: tree.path("out/"), format: writer) }
    }

    @Test func packsNestedFoldersInOrder() async throws {
        let tree = try TempTree()
        try tree.file("src/docs/deep/b.txt", contents: "bee")
        try tree.file("src/docs/a.txt", contents: "a")
        try tree.directory("src/docs/empty")
        try tree.file("src/top.txt", contents: "top!")
        let answers = Answers()
        let destination = URL(filePath: tree.path("out.lst"))
        let result = try await ArchiveCompression(sources: [tree.ref("src/docs"), tree.ref("src/top.txt")],
                                                  destination: destination, format: ListingWriter())
            .run(handlers: answers.handlers)
        #expect(result.completed.count == 2 && result.skipped == 0 && !result.cancelled)
        #expect(read(tree.path("out.lst")) == """
            directory docs 0
            file docs/a.txt 1
            directory docs/deep 0
            file docs/deep/b.txt 3
            directory docs/empty 0
            file top.txt 4
            """)
        #expect(answers.lastProgress.totalFiles == 3 && answers.lastProgress.doneFiles == 3)
        #expect(answers.lastProgress.totalBytes == 8 && answers.lastProgress.doneBytes == 8)
        // Only the archive is left: no temporary file next to it.
        #expect(entries(in: tree.root) == ["out.lst", "src"])
    }

    @Test func existingArchiveAsksLikeACopy() async throws {
        let tree = try TempTree()
        try tree.file("src/a.txt")
        try tree.file("out.lst", contents: "old")
        let answers = Answers()
        answers.conflict = .skip
        let compression = ArchiveCompression(sources: [tree.ref("src")], destination: URL(filePath: tree.path("out.lst")),
                                             format: ListingWriter())
        let skipped = try await compression.run(handlers: answers.handlers)
        #expect(answers.conflicts == ["out.lst"])
        #expect(skipped.skipped == 1 && skipped.completed.isEmpty)
        #expect(read(tree.path("out.lst")) == "old")

        answers.conflict = .cancel
        #expect(try await compression.run(handlers: answers.handlers).cancelled)
        #expect(read(tree.path("out.lst")) == "old")

        answers.conflict = .overwrite
        let replaced = try await compression.run(handlers: answers.handlers)
        #expect(replaced.completed.count == 1)
        #expect(read(tree.path("out.lst"))?.hasPrefix("directory src") == true)
        #expect(entries(in: tree.root) == ["out.lst", "src"])
    }

    @Test func cancelledOrFailedWritesLeaveNothing() async throws {
        let tree = try TempTree()
        try tree.file("src/a.txt")
        let answers = Answers()
        let cancelled = try await ArchiveCompression(sources: [tree.ref("src")], destination: URL(filePath: tree.path("out.zip")),
                                                     format: CancellingWriter())
            .run(handlers: answers.handlers)
        #expect(cancelled.cancelled && cancelled.completed.isEmpty)
        #expect(entries(in: tree.root) == ["src"])

        answers.error = .skip
        let failed = try await ArchiveCompression(sources: [tree.ref("src")], destination: URL(filePath: tree.path("out.lst")),
                                                  format: ListingWriter(failures: 1))
            .run(handlers: answers.handlers)
        #expect(answers.errors == ["out.lst"])
        #expect(failed.completed.isEmpty && failed.skipped == 1)
        #expect(entries(in: tree.root) == ["src"])
    }

    @Test func unreadableFilesCanBeSkipped() async throws {
        let tree = try TempTree()
        try tree.file("src/ok.txt")
        let locked = try tree.file("src/locked.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked) }
        let answers = Answers()
        answers.error = .skip
        let result = try await ArchiveCompression(sources: [tree.ref("src")], destination: URL(filePath: tree.path("out.lst")),
                                                  format: ListingWriter())
            .run(handlers: answers.handlers)
        #expect(answers.errors == ["locked.txt"])
        // Packed without it; the folder counts as incomplete, so it stays marked.
        #expect(result.skipped == 1 && result.completed.isEmpty)
        #expect(read(tree.path("out.lst")) == "directory src 0\nfile src/ok.txt 1")
    }

    @Test func archiveNeverGoesIntoWhatItPacks() throws {
        let tree = try TempTree()
        try tree.file("src/a.txt")
        try tree.file("other/a.txt")
        let writer = ListingWriter()
        #expect(throws: FileSystemError.self) {
            try ArchiveCompression(sources: [tree.ref("src")], destination: URL(filePath: tree.path("src/inner.lst")), format: writer).validate()
        }
        #expect(throws: FileSystemError.self) {
            try ArchiveCompression(sources: [tree.ref("src/a.txt")], destination: URL(filePath: tree.path("src/a.txt")), format: writer).validate()
        }
        // Two top-level items with one name would collide inside the archive.
        #expect(throws: FileSystemError.self) {
            try ArchiveCompression(sources: [tree.ref("src/a.txt"), tree.ref("other/a.txt")],
                                   destination: URL(filePath: tree.path("out.lst")), format: writer).validate()
        }
        #expect(throws: FileSystemError.self) {
            try ArchiveCompression(sources: [], destination: URL(filePath: tree.path("out.lst")), format: writer).validate()
        }
    }

    @Test func registeredWritersAreOffered() {
        let registry = ProviderRegistry()
        #expect(registry.archiveWriters.isEmpty)
        registry.register(writer: ListingWriter())
        #expect(registry.archiveWriters.map(\.id) == ["list"])
    }
}

struct ArchiveExtractionTests {
    @Test(arguments: [
        ("photos.zip", "photos"),
        ("v1.2.7z", "v1.2"),
        ("logs.tar.gz", "logs"),
        (".zip", ".zip contents"),
    ])
    func folderIsNamedAfterTheArchive(name: String, expected: String) {
        #expect(ArchiveExtraction.folderName(forArchiveNamed: name) == expected)
    }

    @Test func singleTopLevelItemSkipsTheExtraFolder() {
        let base = URL(filePath: "/tmp/out", directoryHint: .isDirectory)
        let single = ArchiveExtraction.target(forArchiveNamed: "app.zip", topLevelCount: 1, in: base)
        #expect(single.directory.path(percentEncoded: false).hasSuffix("/tmp/out/"))
        let many = ArchiveExtraction.target(forArchiveNamed: "app.zip", topLevelCount: 3, in: base)
        #expect(LocalFileSystemProvider.path(of: many.directory) == "/tmp/out/app")
        #expect(many.createsDirectory && many.newName == nil)
    }

    @Test func baseFolderMustBeAbsoluteAndNotAFile() throws {
        let tree = try TempTree()
        let file = try tree.file("a.txt")
        #expect(LocalFileSystemProvider.path(of: try ArchiveExtraction.resolveBase(typed: tree.path("new/folder"))) == tree.path("new/folder"))
        #expect(throws: FileSystemError.self) { try ArchiveExtraction.resolveBase(typed: file) }
        #expect(throws: FileSystemError.self) { try ArchiveExtraction.resolveBase(typed: "relative") }
    }
}
