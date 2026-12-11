import Foundation
import Testing
@testable import CatCore

struct FolderSizeTests {
    /// Files at any depth and hidden ones count; a symlink isn't followed; hard links count once.
    @Test func sumsFilesBelowTheFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FolderSize-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let deep = root.appendingPathComponent("a/b")
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data(count: 100).write(to: root.appendingPathComponent("one"))
        try Data(count: 20).write(to: root.appendingPathComponent(".hidden"))
        try Data(count: 3).write(to: deep.appendingPathComponent("three"))
        try FileManager.default.linkItem(at: deep.appendingPathComponent("three"), to: root.appendingPathComponent("a/hardlink"))
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("FolderSize-big-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: outside) }
        try Data(count: 5000).write(to: outside)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: outside)

        let folder = ResourceRef(LocalFileSystemProvider.shared, root.path)
        #expect(try await FolderSize.total(of: folder) == 123)
    }

    @Test func emptyFolderIsZero() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("FolderSize-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try await FolderSize.total(of: ResourceRef(LocalFileSystemProvider.shared, root.path)) == 0)
    }
}
