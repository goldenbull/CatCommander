import Darwin
import Foundation

public enum FileNames {
    /// A name for one item: not empty, no "/", not "." or "..".
    public static func validate(_ name: String) throws {
        if name.isEmpty { throw FileSystemError.failed("The name can't be empty") }
        if name.contains("/") { throw FileSystemError.failed("“\(name)”: a name can't contain “/”") }
        if name == "." || name == ".." { throw FileSystemError.failed("“\(name)” isn't a valid name") }
        if name.utf8.count > 255 { throw FileSystemError.failed("The name is too long") }
    }

    /// Finder's name for a duplicate in the same folder: "report copy.pdf", then
    /// "report copy 2.pdf", … The extension stays last; a name starting with "." (".zshrc") has
    /// none. `taken` says whether a name is already used in the folder.
    public static func duplicateName(of name: String, taken: (String) -> Bool) -> String {
        var base = name, ext = ""
        if let dot = name.lastIndex(of: "."), dot != name.startIndex {
            base = String(name[..<dot])
            ext = String(name[dot...])
        }
        var candidate = "\(base) copy\(ext)"
        var number = 2
        while taken(candidate) {
            candidate = "\(base) copy \(number)\(ext)"
            number += 1
        }
        return candidate
    }

    /// `duplicateName(of:taken:)` against the items in a local `directory`.
    public static func duplicateName(of name: String, in directory: URL) -> String {
        duplicateName(of: name) { FileManager.default.fileExists(atPath: directory.appending(path: $0).path(percentEncoded: false)) }
    }
}

/// Create, rename and delete on the local disk.
public enum LocalFileActions {
    /// Creates `name` in `directory`; "a/b/c" creates the whole chain. Returns the first new
    /// component (the row to put the cursor on).
    @discardableResult
    public static func createDirectory(named name: String, in directory: URL) throws -> URL {
        let components = name.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !components.isEmpty, !name.hasPrefix("/") else { throw FileSystemError.failed("The name can't be empty") }
        try components.forEach(FileNames.validate)
        let target = components.reduce(directory) { $0.appending(path: $1) }
        if FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) {
            throw FileSystemError.failed("“\(name)” already exists")
        }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        return directory.appending(path: components[0])
    }

    /// Renames in place. A change of letter case alone works on case-insensitive volumes too;
    /// any other existing item with the new name is an error (never overwritten).
    @discardableResult
    public static func rename(_ url: URL, to newName: String) throws -> URL {
        try FileNames.validate(newName)
        let destination = url.deletingLastPathComponent().appending(path: newName)
        let from = url.path(percentEncoded: false), to = destination.path(percentEncoded: false)
        guard from != to else { return url }
        var source = stat(), existing = stat()
        guard lstat(from, &source) == 0 else { throw FileSystemError.notFound(from) }
        if lstat(to, &existing) == 0, existing.st_ino != source.st_ino || existing.st_dev != source.st_dev {
            throw FileSystemError.failed("“\(newName)” already exists")
        }
        guard Darwin.rename(from, to) == 0 else {
            throw FileSystemError.failed("Can't rename “\(url.lastPathComponent)”: \(String(cString: strerror(errno)))")
        }
        return destination
    }

    /// Moves items to the Trash, or deletes them for good. Stops at the first failure, which
    /// names the item; earlier items stay deleted.
    public static func delete(_ urls: [URL], permanently: Bool) async throws {
        try await Task.detached(priority: .userInitiated) {
            for url in urls {
                try Task.checkCancellation()
                do {
                    if permanently {
                        try FileManager.default.removeItem(at: url)
                    } else {
                        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    }
                } catch {
                    throw FileSystemError.failed("Can't delete “\(url.lastPathComponent)”: \(error.localizedDescription)")
                }
            }
        }.value
    }
}
