import Foundation
import Yams

public struct QuickAccessItem: Sendable, Hashable {
    public let name: String
    public let path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

/// A non-fatal problem in the config file: the entry is skipped, everything else applies.
public struct ConfigIssue: Sendable, Hashable, CustomStringConvertible {
    public let line: Int?
    public let message: String
    public var description: String { line.map { "line \($0): \(message)" } ?? message }
}

/// The file as a whole could not be parsed; the caller keeps the previous configuration.
public struct ConfigError: Error, Sendable, CustomStringConvertible {
    public let line: Int?
    public let message: String
    public var description: String { line.map { "config.yaml line \($0): \(message)" } ?? "config.yaml: \(message)" }
}

/// Everything read from `config.yaml`. Missing keys mean "use the default".
public struct AppConfig: Sendable {
    /// Command overrides in file order (order decides collisions between user bindings).
    public var shortcutOverrides: [(Command, [KeyChord])] = []
    public var systemInterception = true
    /// nil = default quick-access folders.
    public var quickAccess: [QuickAccessItem]?
    /// The app "Open Terminal Here" (Cmd+G) uses: a name ("iTerm"), a bundle identifier
    /// ("com.mitchellh.ghostty") or a path to the .app. nil = Terminal.
    public var terminal: String?
    public var issues: [ConfigIssue] = []

    public init() {}

    public var keymap: Keymap { Keymap(overrides: shortcutOverrides) }

    public static func load(from url: URL) throws -> AppConfig {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return AppConfig() }
        let text: String
        do {
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw ConfigError(line: nil, message: error.localizedDescription)
        }
        return try parse(text)
    }

    public static func parse(_ yaml: String) throws -> AppConfig {
        var config = AppConfig()
        let root: Node?
        do {
            root = try Yams.compose(yaml: yaml)
        } catch let error as YamlError {
            throw ConfigError(line: error.line, message: error.problem)
        } catch {
            throw ConfigError(line: nil, message: String(describing: error))
        }
        guard let root else { return config }                 // empty file
        guard let mapping = root.mapping else {
            throw ConfigError(line: root.mark?.line, message: "the top level must be a mapping")
        }

        for (keyNode, value) in mapping {
            switch keyNode.string {
            case "shortcuts": config.readShortcuts(value)
            case "quickAccess": config.readQuickAccess(value)
            case "terminal":
                if let name = value.string, !name.isEmpty { config.terminal = name } else { config.issue(value, "terminal must be an app name, bundle identifier or path") }
            default:
                config.issue(keyNode, "unknown setting \"\(keyNode.string ?? "?")\"")
            }
        }
        return config
    }

    private mutating func readShortcuts(_ node: Node) {
        guard let mapping = node.mapping else {
            if node.null == nil { issue(node, "shortcuts must be a mapping of command: keys") }
            return
        }
        for (keyNode, value) in mapping {
            let name = keyNode.string ?? ""
            if name == "systemInterception" {
                if let flag = value.bool { systemInterception = flag } else { issue(value, "systemInterception must be true or false") }
                continue
            }
            guard let command = Command(rawValue: name) else {
                issue(keyNode, "unknown command \"\(name)\"")
                continue
            }
            let texts: [(String, Node)]
            if value.null != nil {
                texts = []
            } else if let sequence = value.sequence {
                texts = sequence.compactMap { item in item.string.map { ($0, item) } }
            } else if let single = value.string {
                texts = [(single, value)]
            } else {
                issue(value, "\(name): expected a key, a list of keys or []")
                continue
            }
            var chords: [KeyChord] = []
            for (text, textNode) in texts {
                do { chords.append(try KeyChord.parse(text)) } catch { issue(textNode, "\(name): \(error)") }
            }
            // A binding whose keys all failed to parse is dropped rather than unbinding the command.
            if chords.isEmpty && !texts.isEmpty { continue }
            shortcutOverrides.append((command, chords))
        }
    }

    private mutating func readQuickAccess(_ node: Node) {
        guard let sequence = node.sequence else {
            issue(node, "quickAccess must be a list")
            return
        }
        var items: [QuickAccessItem] = []
        for entry in sequence {
            if let path = entry.string {
                items.append(QuickAccessItem(name: VirtualPath.lastComponent(path), path: path))
            } else if let mapping = entry.mapping, let path = mapping["path"]?.string {
                items.append(QuickAccessItem(name: mapping["name"]?.string ?? VirtualPath.lastComponent(path), path: path))
            } else {
                issue(entry, "quickAccess entries need a path")
            }
        }
        quickAccess = items
    }

    private mutating func issue(_ node: Node, _ message: String) {
        issues.append(ConfigIssue(line: node.mark?.line, message: message))
    }
}

private extension YamlError {
    var line: Int? {
        switch self {
        case .scanner(_, _, let mark, _), .parser(_, _, let mark, _), .composer(_, _, let mark, _): mark.line
        default: nil
        }
    }

    var problem: String {
        switch self {
        case .scanner(_, let problem, _, _), .parser(_, let problem, _, _), .composer(_, let problem, _, _): problem
        default: String(describing: self)
        }
    }
}
