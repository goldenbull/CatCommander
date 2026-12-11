import Foundation
import Testing
@testable import CatCore

struct NamePatternTests {
    @Test func plainTextIsContained() throws {
        let pattern = try #require(try NamePattern("101", mode: .name))
        #expect(pattern.matches("20201012"))
        #expect(pattern.matches("101"))
        #expect(!pattern.matches("1001"))
        let accents = try #require(try NamePattern("cafe", mode: .name))
        #expect(accents.matches("Le Café.txt"))
    }

    @Test func wildcardsMatchTheWholeName() throws {
        let jpg = try #require(try NamePattern("*.JPG", mode: .name))
        #expect(jpg.matches("photo.jpg"))
        #expect(!jpg.matches("photo.jpg.bak"))
        let question = try #require(try NamePattern("img_??.png", mode: .name))
        #expect(question.matches("IMG_01.png"))
        #expect(!question.matches("img_001.png"))
        let set = try #require(try NamePattern("[!a]*.(1)", mode: .name))
        #expect(set.matches("b.(1)"))
        #expect(!set.matches("a.(1)"))
        #expect(!set.matches("bx(1)"))
    }

    @Test func regexSearchesTheName() throws {
        let pattern = try #require(try NamePattern(#"^\d{8}\.cf"#, mode: .regex))
        #expect(pattern.matches("20201012.cf_stka.parquet"))
        #expect(!pattern.matches("x20201012.cf"))
        #expect(throws: NameFilter.InvalidPattern.self) { try NamePattern("(", mode: .regex) }
        #expect(try NamePattern("", mode: .regex) == nil)
    }
}

struct FileSearchTests {
    @Test func findsFilesAndFoldersBreadthFirst() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Search-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "a101/deep/x101"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "b"), withIntermediateDirectories: true)
        for file in ["101.txt", "b/c101.parquet", "a101/deep/x101/z101.txt", "b/other.txt"] {
            try Data().write(to: root.appending(path: file))
        }
        try fm.createSymbolicLink(at: root.appending(path: "link101"), withDestinationURL: root.appending(path: "b"))

        let provider = LocalFileSystemProvider.shared
        let pattern = try #require(try NamePattern("101", mode: .name))
        var found: [ListingEntry] = []
        for try await batch in FileSearch.run(in: ResourceRef(provider, root.path), matching: pattern) {
            found += batch
        }
        #expect(found.map(\.item.name) == ["101.txt", "a101", "link101", "c101.parquet", "x101", "z101.txt"])
        let z = try #require(found.last)
        #expect(z.relativeDirectory == "a101/deep/x101")
        #expect(z.container.path == root.path + "/a101/deep/x101")
    }

    @Test func missingRootThrows() async throws {
        let pattern = try #require(try NamePattern("x", mode: .name))
        let missing = ResourceRef(LocalFileSystemProvider.shared, "/no/such/folder-\(UUID().uuidString)")
        await #expect(throws: (any Error).self) {
            for try await _ in FileSearch.run(in: missing, matching: pattern) {}
        }
    }
}
