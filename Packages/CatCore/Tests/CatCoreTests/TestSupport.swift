import Foundation
@testable import CatCore

/// A throwaway directory tree under the system temp dir, removed on deinit.
final class TempTree {
    let root: String

    init() throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "catcore-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = base.path(percentEncoded: false).trimmingSuffix("/")
    }

    deinit {
        try? FileManager.default.removeItem(atPath: root)
    }

    func path(_ relative: String) -> String { root + "/" + relative }

    @discardableResult
    func file(_ relative: String, contents: String = "x") throws -> String {
        let full = path(relative)
        try FileManager.default.createDirectory(atPath: VirtualPath.parent(of: full)!, withIntermediateDirectories: true)
        try contents.write(toFile: full, atomically: true, encoding: .utf8)
        return full
    }

    @discardableResult
    func directory(_ relative: String) throws -> String {
        let full = path(relative)
        try FileManager.default.createDirectory(atPath: full, withIntermediateDirectories: true)
        return full
    }

    func ref(_ relative: String = "") -> ResourceRef {
        ResourceRef(LocalFileSystemProvider.shared, relative.isEmpty ? root : path(relative))
    }
}

/// In-memory provider for listing/navigation tests that need a controllable namespace.
final class MemoryProvider: FileSystemProvider, @unchecked Sendable {
    let id: String
    let displayName = "Memory"
    var tree: [String: [FileItem]]
    var failing: Set<String> = []

    init(id: String = "memory", tree: [String: [FileItem]]) {
        self.id = id
        self.tree = tree
    }

    func list(_ path: String) async throws -> [FileItem] {
        if failing.contains(path) { throw FileSystemError.accessDenied(path) }
        guard let items = tree[path] else { throw FileSystemError.notFound(path) }
        return items
    }

    func externalAddress(for path: String) -> String { "mem:" + path }

    static func dir(_ path: String) -> FileItem {
        FileItem(name: VirtualPath.lastComponent(path), path: path, kind: .directory)
    }

    static func file(_ path: String, size: Int64 = 1) -> FileItem {
        FileItem(name: VirtualPath.lastComponent(path), path: path, kind: .file, size: size)
    }
}

extension AsyncThrowingStream where Element == [ListingEntry] {
    func collect() async throws -> [ListingEntry] {
        var all: [ListingEntry] = []
        for try await batch in self { all.append(contentsOf: batch) }
        return all
    }
}
