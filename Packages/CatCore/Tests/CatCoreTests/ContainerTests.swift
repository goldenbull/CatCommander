import Foundation
import Testing
@testable import CatCore

/// Test format: `FAKE` header, then `;`-separated entries `path=contents` (`dir/` for folders,
/// `b64:` contents for binary/nested archives). A `password=...` entry protects the archive.
struct FakePlugin: ContainerFormatPlugin {
    let id = "fake"
    let fileExtensions = ["fake"]

    func canOpen(header: Data) -> Bool { header.starts(with: Data("FAKE".utf8)) }

    func open(_ file: URL, password: String?) throws -> any ArchiveReader {
        let text = try String(contentsOf: file, encoding: .utf8)
        var entries: [(ArchiveEntry, Data)] = []
        var required: String?
        for (index, part) in text.split(separator: ";").dropFirst().enumerated() {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            if pair[0] == "password" { required = pair[1]; continue }
            let raw = pair.count > 1 ? pair[1] : ""
            let data = raw.hasPrefix("b64:") ? Data(base64Encoded: String(raw.dropFirst(4)))! : Data(raw.utf8)
            entries.append((ArchiveEntry(path: pair[0], isDirectory: pair[0].hasSuffix("/"), size: Int64(data.count), index: index), data))
        }
        if let required {
            guard let password else { throw FileSystemError.passwordRequired(file.path) }
            guard password == required else { throw FileSystemError.wrongPassword(file.path) }
        }
        return FakeReader(items: entries)
    }

    static func archive(_ entries: [String]) -> String { (["FAKE"] + entries).joined(separator: ";") }
}

final class FakeReader: ArchiveReader, @unchecked Sendable {
    let items: [(ArchiveEntry, Data)]
    init(items: [(ArchiveEntry, Data)]) { self.items = items }

    func entries() throws -> [ArchiveEntry] { items.map(\.0) }

    func extract(_ entry: ArchiveEntry, to destination: URL, password: String?) throws {
        try items.first { $0.0.index == entry.index }!.1.write(to: destination)
    }
}

@Suite struct ArchiveIndexTests {
    @Test func normalizesAndRejectsTraversal() {
        #expect(ArchiveIndex.normalize("a\\b/./c/") == "/a/b/c")
        #expect(ArchiveIndex.normalize("/x//y") == "/x/y")
        #expect(ArchiveIndex.normalize("../etc/passwd") == nil)
        #expect(ArchiveIndex.normalize("a/../../b") == nil)
        #expect(ArchiveIndex.normalize("./") == nil)
    }

    @Test func addsImplicitDirectories() {
        let index = ArchiveIndex([
            ArchiveEntry(path: "docs/guide/intro.md", isDirectory: false, size: 3),
            ArchiveEntry(path: "readme.txt", isDirectory: false),
            ArchiveEntry(path: "../evil", isDirectory: false),
        ])
        #expect(Set(index.directories["/"]!.map(\.name)) == ["docs", "readme.txt"])
        #expect(index.directories["/docs"]!.map(\.name) == ["guide"])
        #expect(index.directories["/docs/guide"]!.first?.size == 3)
        #expect(index.rejected == ["../evil"])
    }
}

@Suite struct ContainerRegistryTests {
    private func makeRegistry() -> ProviderRegistry {
        let registry = ProviderRegistry()
        registry.register(FakePlugin())
        return registry
    }

    @Test func entersArchiveAndLeavesToContainingFolder() async throws {
        let tree = try TempTree()
        let path = try tree.file("pack.fake", contents: FakePlugin.archive(["docs/a.txt=hello", "top.txt=x"]))
        let registry = makeRegistry()
        let item = try LocalFileSystemProvider.shared.item(at: path)
        #expect(registry.isContainer(item, in: registry.local))

        let root = try #require(try await registry.enterTarget(for: item, in: registry.local))
        let names = try await root.provider.list("/").map(\.name).sorted()
        #expect(names == ["docs", "top.txt"])
        #expect(root.provider.externalAddress(for: "/docs") == path + "!/docs")
        #expect(root.provider.exitTarget == BackNavigation(target: tree.ref(), select: ResourceRef(registry.local, path)))

        let file = try await (root.provider as! ArchiveFileSystemProvider).extractToTemporaryFile("/docs/a.txt")
        #expect(try String(contentsOf: file, encoding: .utf8) == "hello")
    }

    @Test func resolvesAddressesIncludingNestedContainers() async throws {
        let tree = try TempTree()
        let inner = Data(FakePlugin.archive(["deep/x.txt=1"]).utf8).base64EncodedString()
        let path = try tree.file("outer.fake", contents: FakePlugin.archive(["sub/inner.fake=b64:\(inner)", "f.txt=2"]))
        let registry = makeRegistry()

        let file = try await registry.resolve(address: path + "!/f.txt")
        #expect(file.location.path == "/")
        #expect(file.select?.path == "/f.txt")

        let nested = try await registry.resolve(address: path + "!/sub/inner.fake!/deep")
        #expect(nested.location.path == "/deep")
        #expect(nested.location.externalAddress == path + "!/sub/inner.fake!/deep")
        #expect(try await nested.location.provider.list("/deep").map(\.name) == ["x.txt"])
        // Leaving the inner archive lands inside the outer one, on the inner archive.
        let exit = try #require(nested.location.provider.exitTarget)
        #expect(exit.target.externalAddress == path + "!/sub")
        #expect(exit.select?.name == "inner.fake")
    }

    @Test func passwordIsRequiredThenRemembered() async throws {
        let tree = try TempTree()
        let path = try tree.file("secret.fake", contents: FakePlugin.archive(["password=pw", "a.txt=1"]))
        let registry = makeRegistry()
        let item = try LocalFileSystemProvider.shared.item(at: path)

        await #expect(throws: FileSystemError.passwordRequired(path)) {
            _ = try await registry.enterTarget(for: item, in: registry.local)
        }
        await #expect(throws: FileSystemError.wrongPassword(path)) {
            _ = try await registry.enterTarget(for: item, in: registry.local, password: "nope")
        }
        _ = try await registry.enterTarget(for: item, in: registry.local, password: "pw")
        #expect(registry.rememberedPassword(for: path) == "pw")
        // Cached container: entering again needs no password.
        _ = try await registry.enterTarget(for: item, in: registry.local)
    }
}
