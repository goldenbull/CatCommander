/// Helpers for provider-local paths: always `/`-rooted, `/`-separated, no trailing slash
/// except the root itself. Pure string manipulation - no file system access.
public enum VirtualPath {
    public static let root = "/"

    /// Collapses repeated slashes, `.` and `..` components and the trailing slash.
    /// `..` above the root stays at the root.
    public static func normalize(_ path: String) -> String {
        var stack: [Substring] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..": _ = stack.popLast()
            default: stack.append(component)
            }
        }
        return "/" + stack.joined(separator: "/")
    }

    public static func components(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    /// Parent of `path`, or nil for the root.
    public static func parent(of path: String) -> String? {
        let normalized = normalize(path)
        guard normalized != root else { return nil }
        guard let slash = normalized.lastIndex(of: "/"), slash != normalized.startIndex else { return root }
        return String(normalized[..<slash])
    }

    public static func lastComponent(_ path: String) -> String {
        components(path).last ?? root
    }

    public static func join(_ parent: String, _ name: String) -> String {
        parent == root ? "/" + name : parent + "/" + name
    }

    /// `path` relative to `ancestor` ("" when equal), or nil when `path` is not inside it.
    public static func relative(_ path: String, to ancestor: String) -> String? {
        let path = normalize(path)
        let ancestor = normalize(ancestor)
        if path == ancestor { return "" }
        let prefix = ancestor == root ? root : ancestor + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }
}
