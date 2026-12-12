import Darwin
import Foundation

/// Where files taken out of archives go (to open, preview or enter them): one folder per running
/// CatCommander, removed when it quits. Folders left by a copy that is no longer running (a
/// crash) are removed at the next launch. Files stay until then, because an app may still have
/// one open.
public enum TemporaryFiles {
    static let parent = FileManager.default.temporaryDirectory.appending(path: "CatCommander", directoryHint: .isDirectory)
    public static let root = parent.appending(path: "\(getpid())", directoryHint: .isDirectory)

    /// A new, empty folder for one extracted file.
    static func makeFolder() throws -> URL {
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// At quit.
    public static func removeAll() {
        try? FileManager.default.removeItem(at: root)
    }

    /// At launch: the folders of copies that aren't running any more. Other names (the layout of
    /// earlier versions, which a running older copy may still use) go once they are a day old.
    public static func removeStale() {
        let fileManager = FileManager.default
        let names = (try? fileManager.contentsOfDirectory(atPath: parent.path(percentEncoded: false))) ?? []
        for name in names {
            let folder = parent.appending(path: name, directoryHint: .isDirectory)
            if let pid = pid_t(name) {
                if pid == getpid() || isRunning(pid) { continue }
            } else {
                let modified = (try? fileManager.attributesOfItem(atPath: folder.path(percentEncoded: false)))?[.modificationDate] as? Date
                if let modified, modified > Date().addingTimeInterval(-86_400) { continue }
            }
            try? fileManager.removeItem(at: folder)
        }
    }

    private static func isRunning(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
