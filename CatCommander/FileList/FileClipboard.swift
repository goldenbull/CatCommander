import AppKit

/// Files on the system clipboard, in the form Finder reads and writes (file URLs), so Copy in
/// Finder and Paste here work together, and the other way round.
///
/// macOS has no "cut" for files: Finder copies, and Opt+Cmd+V moves. Cut here is remembered by
/// the pasteboard's change count, so it ends as soon as anything else is copied.
@MainActor
enum FileClipboard {
    private static var cutChangeCount: Int?

    static func write(_ urls: [URL], cut: Bool) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        cutChangeCount = cut ? pasteboard.changeCount : nil
    }

    static var hasFiles: Bool {
        NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: fileURLsOnly)
    }

    /// The clipboard's files, and whether they were cut here.
    static func read() -> (urls: [URL], isCut: Bool) {
        let pasteboard = NSPasteboard.general
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: fileURLsOnly) as? [URL] ?? []
        return (urls, cutChangeCount == pasteboard.changeCount)
    }

    static func clearCut() { cutChangeCount = nil }

    private static let fileURLsOnly: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
}
