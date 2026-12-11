import Foundation
import Testing
@testable import CatCore

struct FavoriteFoldersTests {
    private func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "Favorites-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: "favorites.json")
    }

    @Test func missingFileIsAnEmptyList() throws {
        #expect(try FavoriteFolders.load(from: temporaryFile()).folders.isEmpty)
    }

    @Test func addRemoveAndRoundTrip() throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var favorites = FavoriteFolders()
        favorites.add(address: "/Users/me/src", name: "src")
        favorites.add(address: "/tmp/a.zip!/docs", name: "docs")
        favorites.add(address: "/Users/me/src/", name: "again")
        #expect(favorites.folders.map(\.name) == ["src", "docs"])
        #expect(favorites.contains(address: "/Users/me/src/"))

        try favorites.save(to: file)
        var loaded = try FavoriteFolders.load(from: file)
        #expect(loaded == favorites)

        loaded.remove(address: "/Users/me/src")
        #expect(loaded.folders == [FavoriteFolder(name: "docs", address: "/tmp/a.zip!/docs")])
    }

    @Test func rootKeepsItsSlash() {
        var favorites = FavoriteFolders()
        favorites.add(address: "/", name: "")
        #expect(favorites.folders == [FavoriteFolder(name: "/", address: "/")])
        #expect(favorites.contains(address: "/"))
    }

    @Test func brokenFileThrows() throws {
        let file = temporaryFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: file)
        #expect(throws: (any Error).self) { try FavoriteFolders.load(from: file) }
    }
}
