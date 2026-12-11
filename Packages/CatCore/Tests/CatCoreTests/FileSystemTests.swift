import Foundation
import Testing
@testable import CatCore

struct VirtualPathTests {
    @Test func normalizes() {
        #expect(VirtualPath.normalize("//a/./b/../c/") == "/a/c")
        #expect(VirtualPath.normalize("/../..") == "/")
        #expect(VirtualPath.normalize("") == "/")
    }

    @Test func parentAndJoin() {
        #expect(VirtualPath.parent(of: "/") == nil)
        #expect(VirtualPath.parent(of: "/a") == "/")
        #expect(VirtualPath.parent(of: "/a/b") == "/a")
        #expect(VirtualPath.join("/", "a") == "/a")
        #expect(VirtualPath.join("/a", "b") == "/a/b")
    }

    @Test func relative() {
        #expect(VirtualPath.relative("/a/b/c", to: "/a") == "b/c")
        #expect(VirtualPath.relative("/a", to: "/a") == "")
        #expect(VirtualPath.relative("/ab", to: "/a") == nil)
        #expect(VirtualPath.relative("/x", to: "/") == "x")
    }
}

struct FileItemTests {
    @Test func extensionRules() {
        #expect(FileItem(name: "a.TAR.GZ", path: "/a.TAR.GZ", kind: .file).fileExtension == "gz")
        #expect(FileItem(name: ".zshrc", path: "/.zshrc", kind: .file).fileExtension == "")
        #expect(FileItem(name: "v1.2", path: "/v1.2", kind: .directory).fileExtension == "")
        #expect(FileItem(name: "a.txt", path: "/a.txt", kind: .file).baseName == "a")
    }

    @Test func permissionsDescription() {
        let item = FileItem(name: "a", path: "/a", kind: .directory, posixPermissions: 0o755)
        #expect(item.permissionsDescription == "drwxr-xr-x")
    }
}

struct LocalProviderTests {
    @Test func listsKindsAndHiddenFlags() async throws {
        let tree = try TempTree()
        try tree.file("plain.txt", contents: "hello")
        try tree.file(".hidden")
        try tree.directory("folder")
        try tree.directory("Thing.app/Contents")
        try FileManager.default.createSymbolicLink(atPath: tree.path("link-to-folder"), withDestinationPath: tree.path("folder"))

        let items = try await LocalFileSystemProvider.shared.list(tree.root)
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })

        #expect(byName["plain.txt"]?.kind == .file)
        #expect(byName["plain.txt"]?.size == 5)
        #expect(byName[".hidden"]?.isHidden == true)
        #expect(byName["folder"]?.isDirectoryLike == true)
        #expect(byName["Thing.app"]?.kind == .package)
        #expect(byName["Thing.app"]?.isDirectoryLike == false)
        #expect(byName["link-to-folder"]?.kind == .symlink)
        #expect(byName["link-to-folder"]?.isDirectoryLike == true)
        #expect(byName["link-to-folder"]?.linkTarget == tree.path("folder"))
    }

    @Test func missingDirectoryThrowsNotFound() async {
        await #expect(throws: FileSystemError.notFound("/no/such/dir")) {
            _ = try await LocalFileSystemProvider.shared.list("/no/such/dir")
        }
    }
}

struct ProviderRegistryTests {
    @Test func resolvesDirectoriesFilesAndTilde() async throws {
        let tree = try TempTree()
        let file = try tree.file("sub/a.txt")
        let registry = ProviderRegistry()

        let directory = try await registry.resolve(address: tree.path("sub") + "/")
        #expect(directory.location == tree.ref("sub"))
        #expect(directory.select == nil)

        let fromFile = try await registry.resolve(address: file)
        #expect(fromFile.location == tree.ref("sub"))
        #expect(fromFile.select == tree.ref("sub/a.txt"))

        let home = try await registry.resolve(address: "~")
        #expect(home.location == registry.homeDirectory)
    }

    @Test func packagesAreEnterableButNotContainers() async throws {
        let tree = try TempTree()
        try tree.directory("Thing.app/Contents")
        let registry = ProviderRegistry()
        let item = try registry.local.item(at: tree.path("Thing.app"))

        #expect(registry.isContainer(item, in: registry.local) == false)
        let target = try await registry.enterTarget(for: item, in: registry.local)
        #expect(target == tree.ref("Thing.app"))
    }
}
