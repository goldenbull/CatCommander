import Foundation
import Testing
@testable import CatCore

/// Acts like Windows App's clipboard files: a zero-filled placeholder whose content is written
/// only when a coordinated reader asks for it.
private final class FillingPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let content: Data

    init(url: URL, content: Data) {
        presentedItemURL = url
        self.content = content
    }

    func relinquishPresentedItem(toReader reader: @escaping @Sendable ((@Sendable () -> Void)?) -> Void) {
        try? content.write(to: presentedItemURL!)
        reader(nil)
    }
}

struct FileCoordinationTests {
    @MainActor @Test func aCoordinatedCopyWaitsForTheProvidingApp() async throws {
        let tree = try TempTree()
        let url = URL(fileURLWithPath: tree.path("Report.xlsx"))
        let content = Data("PK real workbook".utf8)
        try Data(count: content.count).write(to: url)
        let presenter = FillingPresenter(url: url, content: content)
        NSFileCoordinator.addFilePresenter(presenter)
        defer { NSFileCoordinator.removeFilePresenter(presenter) }

        #expect(try Data(contentsOf: url) == Data(count: content.count))
        let read = try await FileCoordination.access([url]) { try Data(contentsOf: url) }
        #expect(read == content)
    }

    @MainActor @Test func withoutFilesTheBodyJustRuns() async throws {
        #expect(try await FileCoordination.access([]) { 42 } == 42)
    }
}
