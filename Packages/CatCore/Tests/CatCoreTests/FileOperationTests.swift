import Foundation
import Testing
@testable import CatCore

/// Records questions and answers them from fixed replies.
private final class Answers: @unchecked Sendable {
    var conflict: (ConflictResolution, Bool) = (.overwrite, false)
    var error: (ErrorResolution, Bool) = (.skip, false)
    var conflicts: [String] = []
    var errors: [String] = []
    var lastProgress = TransferProgress()

    var handlers: TransferHandlers {
        TransferHandlers(
            conflict: { conflict in
                self.conflicts.append(conflict.destination.lastPathComponent)
                return (self.conflict.0, self.conflict.1)
            },
            error: { name, _ in
                self.errors.append(name)
                return (self.error.0, self.error.1)
            },
            progress: { self.lastProgress = $0 })
    }
}

private func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

struct DuplicateNameTests {
    @Test(arguments: [
        ("report.pdf", "report copy.pdf"),
        ("folder", "folder copy"),
        ("App.app", "App copy.app"),
        (".zshrc", ".zshrc copy"),
        ("a.tar.gz", "a.tar copy.gz"),
    ])
    func addsCopyBeforeTheExtension(name: String, expected: String) {
        #expect(FileNames.duplicateName(of: name) { _ in false } == expected)
    }

    @Test func countsUpPastTakenNames() {
        let taken: Set = ["report copy.pdf", "report copy 2.pdf"]
        #expect(FileNames.duplicateName(of: "report.pdf") { taken.contains($0) } == "report copy 3.pdf")
    }
}

struct FileTransferTests {
    @Test func copiesFilesAndFoldersIntoTheTarget() async throws {
        let tree = try TempTree()
        try tree.file("src/a.txt", contents: "A")
        try tree.file("src/dir/deep/b.txt", contents: "B")
        try tree.directory("dst")
        let transfer = FileTransfer(kind: .copy, sources: [tree.ref("src/a.txt"), tree.ref("src/dir")],
                                    target: TransferTarget(directory: URL(filePath: tree.path("dst"))))
        let answers = Answers()
        let result = try await transfer.run(handlers: answers.handlers)

        #expect(read(tree.path("dst/a.txt")) == "A")
        #expect(read(tree.path("dst/dir/deep/b.txt")) == "B")
        #expect(read(tree.path("src/a.txt")) == "A")
        #expect(result.completed == [tree.ref("src/a.txt"), tree.ref("src/dir")])
        #expect(answers.lastProgress.doneFiles == 2 && answers.lastProgress.totalFiles == 2)
        #expect(answers.lastProgress.doneBytes == answers.lastProgress.totalBytes)
    }

    @Test func singleSourceCanTakeANewName() async throws {
        let tree = try TempTree()
        try tree.file("a.txt", contents: "A")
        let target = try TransferTarget.resolve(typed: tree.path("b.txt"), sourceCount: 1)
        #expect(target.directory.path(percentEncoded: false).trimmingSuffix("/") == tree.root && target.newName == "b.txt")
        _ = try await FileTransfer(kind: .copy, sources: [tree.ref("a.txt")], target: target).run(handlers: Answers().handlers)
        #expect(read(tree.path("b.txt")) == "A")
    }

    @Test func typedTargetsResolveLikeTC() async throws {
        let tree = try TempTree()
        try tree.directory("existing")
        try tree.file("a.txt", contents: "A")
        try tree.file("b.txt", contents: "B")
        let existing = try TransferTarget.resolve(typed: tree.path("existing"), sourceCount: 3)
        #expect(existing.newName == nil && !existing.createsDirectory)
        // Several sources and a new path: a folder of that name, created by the transfer only.
        let created = try TransferTarget.resolve(typed: tree.path("new/inner"), sourceCount: 2)
        #expect(created.newName == nil && created.createsDirectory && !exists(tree.path("new")))
        _ = try await FileTransfer(kind: .copy, sources: [tree.ref("a.txt"), tree.ref("b.txt")], target: created)
            .run(handlers: Answers().handlers)
        #expect(read(tree.path("new/inner/a.txt")) == "A" && read(tree.path("new/inner/b.txt")) == "B")
        // A transfer that fails its checks creates nothing.
        let intoItself = try TransferTarget.resolve(typed: tree.path("existing/new"), sourceCount: 2)
        await #expect(throws: FileSystemError.self) {
            _ = try await FileTransfer(kind: .copy, sources: [tree.ref("existing"), tree.ref("a.txt")], target: intoItself)
                .run(handlers: Answers().handlers)
        }
        #expect(!exists(tree.path("existing/new")))
        // One source, missing parent: an error rather than a guess.
        #expect(throws: FileSystemError.self) { try TransferTarget.resolve(typed: tree.path("missing/x.txt"), sourceCount: 1) }
        #expect(throws: FileSystemError.self) { try TransferTarget.resolve(typed: "relative", sourceCount: 1) }
    }

    @Test func conflictsAskAndApplyToAll() async throws {
        let tree = try TempTree()
        try tree.file("src/1.txt", contents: "new1")
        try tree.file("src/2.txt", contents: "new2")
        try tree.file("dst/1.txt", contents: "old1")
        try tree.file("dst/2.txt", contents: "old2")
        let answers = Answers()
        answers.conflict = (.skip, true)
        let result = try await FileTransfer(kind: .copy, sources: [tree.ref("src/1.txt"), tree.ref("src/2.txt")],
                                            target: TransferTarget(directory: URL(filePath: tree.path("dst"))))
            .run(handlers: answers.handlers)
        #expect(answers.conflicts == ["1.txt"])
        #expect(read(tree.path("dst/1.txt")) == "old1" && read(tree.path("dst/2.txt")) == "old2")
        #expect(result.skipped == 2 && result.completed.isEmpty)

        answers.conflict = (.overwrite, false)
        _ = try await FileTransfer(kind: .copy, sources: [tree.ref("src/1.txt")],
                                   target: TransferTarget(directory: URL(filePath: tree.path("dst"))))
            .run(handlers: answers.handlers)
        #expect(read(tree.path("dst/1.txt")) == "new1")
    }

    @Test func cancelFromAConflictStopsTheTransfer() async throws {
        let tree = try TempTree()
        try tree.file("src/1.txt")
        try tree.file("src/2.txt")
        try tree.file("dst/1.txt", contents: "old")
        let answers = Answers()
        answers.conflict = (.cancel, false)
        let result = try await FileTransfer(kind: .copy, sources: [tree.ref("src/1.txt"), tree.ref("src/2.txt")],
                                            target: TransferTarget(directory: URL(filePath: tree.path("dst"))))
            .run(handlers: answers.handlers)
        #expect(result.cancelled)
        #expect(!exists(tree.path("dst/2.txt")))
    }

    @Test func foldersMergeIntoExistingFolders() async throws {
        let tree = try TempTree()
        try tree.file("src/dir/new.txt", contents: "N")
        try tree.file("dst/dir/kept.txt", contents: "K")
        _ = try await FileTransfer(kind: .copy, sources: [tree.ref("src/dir")],
                                   target: TransferTarget(directory: URL(filePath: tree.path("dst"))))
            .run(handlers: Answers().handlers)
        #expect(read(tree.path("dst/dir/new.txt")) == "N" && read(tree.path("dst/dir/kept.txt")) == "K")
    }

    @Test func nothingGoesOntoOrIntoItself() async throws {
        let tree = try TempTree()
        try tree.file("dir/a.txt")
        let onto = FileTransfer(kind: .copy, sources: [tree.ref("dir/a.txt")], target: TransferTarget(directory: URL(filePath: tree.path("dir"))))
        #expect(throws: FileSystemError.self) { try onto.validate() }
        let into = FileTransfer(kind: .move, sources: [tree.ref("dir")], target: TransferTarget(directory: URL(filePath: tree.path("dir/sub"))))
        #expect(throws: FileSystemError.self) { try into.validate() }
    }

    @Test func moveRenamesAndRemovesTheSource() async throws {
        let tree = try TempTree()
        try tree.file("src/dir/a.txt", contents: "A")
        try tree.directory("dst")
        let result = try await FileTransfer(kind: .move, sources: [tree.ref("src/dir")],
                                            target: TransferTarget(directory: URL(filePath: tree.path("dst"))))
            .run(handlers: Answers().handlers)
        #expect(read(tree.path("dst/dir/a.txt")) == "A")
        #expect(!exists(tree.path("src/dir")))
        #expect(result.completed == [tree.ref("src/dir")])
    }

    @Test func mergingMoveKeepsSourcesThatWereSkipped() async throws {
        let tree = try TempTree()
        try tree.file("src/dir/a.txt", contents: "A")
        try tree.file("src/dir/b.txt", contents: "B")
        try tree.file("dst/dir/a.txt", contents: "old")
        let answers = Answers()
        answers.conflict = (.skip, false)
        let result = try await FileTransfer(kind: .move, sources: [tree.ref("src/dir")],
                                            target: TransferTarget(directory: URL(filePath: tree.path("dst"))))
            .run(handlers: answers.handlers)
        #expect(read(tree.path("dst/dir/b.txt")) == "B" && read(tree.path("dst/dir/a.txt")) == "old")
        // Not everything arrived, so the source folder stays.
        #expect(read(tree.path("src/dir/a.txt")) == "A")
        #expect(result.completed.isEmpty)
    }

    @Test func symlinksAreCopiedAsLinks() async throws {
        let tree = try TempTree()
        try tree.file("target.txt")
        try tree.directory("dst")
        try FileManager.default.createSymbolicLink(atPath: tree.path("link"), withDestinationPath: "target.txt")
        _ = try await FileTransfer(kind: .copy, sources: [tree.ref("link")], target: TransferTarget(directory: URL(filePath: tree.path("dst"))))
            .run(handlers: Answers().handlers)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: tree.path("dst/link")) == "target.txt")
    }

    @Test func errorsCanBeSkipped() async throws {
        let tree = try TempTree()
        try tree.file("src/a.txt")
        try tree.directory("dst/locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: tree.path("dst/locked"))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tree.path("dst/locked")) }
        let answers = Answers()
        let result = try await FileTransfer(kind: .copy, sources: [tree.ref("src/a.txt")],
                                            target: TransferTarget(directory: URL(filePath: tree.path("dst/locked"))))
            .run(handlers: answers.handlers)
        #expect(answers.errors == ["a.txt"])
        #expect(result.skipped == 1 && result.completed.isEmpty)
    }
}

struct LocalFileActionTests {
    @Test func createsNestedFoldersAndReportsTheFirst() throws {
        let tree = try TempTree()
        let first = try LocalFileActions.createDirectory(named: "a/b/c", in: URL(filePath: tree.root))
        #expect(first.lastPathComponent == "a")
        #expect(exists(tree.path("a/b/c")))
        #expect(throws: FileSystemError.self) { try LocalFileActions.createDirectory(named: "a/b/c", in: URL(filePath: tree.root)) }
        #expect(throws: FileSystemError.self) { try LocalFileActions.createDirectory(named: "..", in: URL(filePath: tree.root)) }
    }

    @Test func renameNeverOverwrites() throws {
        let tree = try TempTree()
        try tree.file("a.txt", contents: "A")
        try tree.file("b.txt", contents: "B")
        #expect(throws: FileSystemError.self) { try LocalFileActions.rename(URL(filePath: tree.path("a.txt")), to: "b.txt") }
        #expect(throws: FileSystemError.self) { try LocalFileActions.rename(URL(filePath: tree.path("a.txt")), to: "x/y") }
        try LocalFileActions.rename(URL(filePath: tree.path("a.txt")), to: "c.txt")
        #expect(read(tree.path("c.txt")) == "A" && !exists(tree.path("a.txt")))
    }

    @Test func caseOnlyRenameWorks() throws {
        let tree = try TempTree()
        try tree.file("name.txt")
        try LocalFileActions.rename(URL(filePath: tree.path("name.txt")), to: "Name.txt")
        #expect(try FileManager.default.contentsOfDirectory(atPath: tree.root) == ["Name.txt"])
    }

    @Test func permanentDeleteRemovesTrees() async throws {
        let tree = try TempTree()
        try tree.file("dir/a.txt")
        try tree.file("b.txt")
        try await LocalFileActions.delete([URL(filePath: tree.path("dir")), URL(filePath: tree.path("b.txt"))], permanently: true)
        #expect(!exists(tree.path("dir")) && !exists(tree.path("b.txt")))
    }
}
