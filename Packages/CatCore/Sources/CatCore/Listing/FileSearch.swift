import Foundation

/// What the Find dialog (Opt+F7) looks for in names.
///
/// - `name`: like `find -iname`. With `*`, `?` or `[…]` the pattern must match the whole name
///   ("*.jpg", "IMG_????.png"); without wildcards it only has to appear somewhere in the name,
///   as in TC ("101" finds "20201012"). Case and accents are ignored.
/// - `regex`: a regular expression searched anywhere in the name, ignoring case.
public struct NamePattern: Sendable {
    public enum Mode: Sendable, Hashable {
        case name
        case regex
    }

    public let text: String
    public let mode: Mode
    private let contained: String?
    private let regex: SendableRegex?

    /// Nil for an empty pattern; throws `NameFilter.InvalidPattern` for a bad regular expression.
    public init?(_ text: String, mode: Mode) throws {
        self.text = text
        self.mode = mode
        guard !text.isEmpty else { return nil }
        if mode == .name, !text.contains(where: { "*?[".contains($0) }) {
            contained = Self.fold(text)
            regex = nil
            return
        }
        contained = nil
        let pattern = mode == .regex ? text : Self.regex(fromGlob: text)
        do {
            regex = SendableRegex(try NSRegularExpression(pattern: pattern, options: [.caseInsensitive]))
        } catch {
            throw NameFilter.InvalidPattern(message: mode == .regex ? "Invalid regular expression" : "Invalid pattern")
        }
    }

    public func matches(_ name: String) -> Bool {
        if let contained { return Self.fold(name).contains(contained) }
        guard let regex else { return false }
        return regex.value.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
    }

    private static func fold(_ string: String) -> String {
        string.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// `*` any run, `?` one character, `[abc]` / `[!abc]` a set; everything else literal.
    static func regex(fromGlob glob: String) -> String {
        var result = "^"
        var inSet = false
        for character in glob {
            if inSet {
                if character == "]" { inSet = false; result.append("]") }
                else if character == "\\" { result.append("\\\\") }
                else { result.append(character) }
                continue
            }
            switch character {
            case "*": result += ".*"
            case "?": result += "."
            case "[":
                inSet = true
                result += "["
            default: result += NSRegularExpression.escapedPattern(for: String(character))
            }
        }
        if inSet { result += "]" }
        // "[!a]" is the glob spelling of "[^a]".
        return result.replacingOccurrences(of: "[!", with: "[^") + "$"
    }
}

/// Searches a folder and everything below it for names matching a pattern, like `find`.
///
/// Folders are walked level by level, so shallow matches come first. Hidden items are included;
/// symlinks and packages (.app, …) are reported but not entered, and unreadable subfolders are
/// skipped. Works in archives too, through the folder's provider.
public enum FileSearch {
    public static func run(in root: ResourceRef, matching pattern: NamePattern,
                           flushInterval: Duration = .milliseconds(100)) -> AsyncThrowingStream<[ListingEntry], Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    try await walk(root, pattern, flushInterval) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func walk(_ root: ResourceRef, _ pattern: NamePattern, _ flushInterval: Duration,
                             emit: ([ListingEntry]) -> Void) async throws {
        let provider = root.provider
        let isLocal = provider is LocalFileSystemProvider
        var pending = [root.path]
        var next = 0
        var batch: [ListingEntry] = []
        let clock = ContinuousClock()
        var lastFlush = clock.now
        while next < pending.count {
            try Task.checkCancellation()
            let folder = pending[next]
            next += 1
            let items: [FileItem]
            do {
                items = isLocal ? try LocalFileSystemProvider.listSync(folder) : try await provider.list(folder)
            } catch {
                if folder == root.path { throw error }
                continue
            }
            let container = ResourceRef(provider, folder)
            let relative = VirtualPath.relative(folder, to: root.path) ?? ""
            for item in items.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                if pattern.matches(item.name) {
                    batch.append(ListingEntry(item: item, provider: provider, container: container, relativeDirectory: relative))
                }
                if item.kind == .directory { pending.append(item.path) }
            }
            if !batch.isEmpty, clock.now - lastFlush >= flushInterval {
                emit(batch)
                batch = []
                lastFlush = clock.now
            }
            if next > 4096 {                       // keep the queue from growing without bound
                pending.removeFirst(next)
                next = 0
            }
        }
        if !batch.isEmpty { emit(batch) }
    }
}
