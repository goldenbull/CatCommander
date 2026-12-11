import Foundation
import Testing
@testable import CatCore

struct WindowSessionTests {
    @Test func roundTrip() throws {
        let session = WindowSession(
            left: .init(tabs: [.init(address: "/Users/me"), .init(address: "/tmp/a.zip!/docs", showHidden: true)], activeTab: 1),
            right: .init(tabs: [.init(address: "/", treeMode: true)]),
            rightIsActive: true)
        #expect(WindowSession.decode(try session.encoded()) == session)
    }

    @Test func unusableDataIsNil() {
        #expect(WindowSession.decode(nil) == nil)
        #expect(WindowSession.decode(Data("nope".utf8)) == nil)
        let empty = WindowSession(left: .init(tabs: []), right: .init(tabs: [.init(address: "/")]))
        #expect(WindowSession.decode(try? empty.encoded()) == nil)
    }

    @Test func activeIndexStaysInRange() {
        let tabs = [WindowSession.Tab(address: "/"), WindowSession.Tab(address: "/tmp")]
        #expect(WindowSession.Panel(tabs: tabs, activeTab: 5).activeIndex == 1)
        #expect(WindowSession.Panel(tabs: tabs, activeTab: -1).activeIndex == 0)
    }

    @Test func startFolderFallsBackToAnExistingParent() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Session-\(UUID().uuidString)").path(percentEncoded: false)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/")).split(separator: "/").joined(separator: "/")
        let base = "/" + root
        defer { try? FileManager.default.removeItem(atPath: base) }
        try FileManager.default.createDirectory(atPath: base + "/kept", withIntermediateDirectories: true)

        #expect(WindowSession.startFolder(for: base + "/kept")! == (base + "/kept", true))
        #expect(WindowSession.startFolder(for: base + "/kept/")! == (base + "/kept", true))
        #expect(WindowSession.startFolder(for: base + "/kept/gone/deeper")! == (base + "/kept", false))
        #expect(WindowSession.startFolder(for: base + "/kept/a.zip!/docs")! == (base + "/kept", false))
        #expect(WindowSession.startFolder(for: "relative/path") == nil)
    }
}
