import Foundation

public enum FileItemKind: Sendable, Hashable {
    case file
    case directory
    /// A directory the system presents as a single document (`.app`, `.bundle`, `.pages`, ...).
    /// Listed and opened like a file; `enterItem` browses its contents.
    case package
    case symlink
}

/// One entry of a provider's namespace. `path` is provider-local and always `/`-rooted.
public struct FileItem: Sendable, Hashable {
    public let name: String
    public let path: String
    public let kind: FileItemKind
    /// Whether navigating into the item lists it in place: directories and symlinks to
    /// directories. Packages are deliberately excluded (see `FileItemKind.package`).
    public let isDirectoryLike: Bool
    /// Uncompressed size; nil for directories and when unknown.
    public let size: Int64?
    /// Compressed size inside an archive; nil elsewhere.
    public let packedSize: Int64?
    public let modified: Date?
    public let isHidden: Bool
    public let posixPermissions: UInt16?
    public let linkTarget: String?
    public let isEncrypted: Bool

    public init(
        name: String,
        path: String,
        kind: FileItemKind,
        isDirectoryLike: Bool? = nil,
        size: Int64? = nil,
        packedSize: Int64? = nil,
        modified: Date? = nil,
        isHidden: Bool? = nil,
        posixPermissions: UInt16? = nil,
        linkTarget: String? = nil,
        isEncrypted: Bool = false
    ) {
        self.name = name
        self.path = path
        self.kind = kind
        self.isDirectoryLike = isDirectoryLike ?? (kind == .directory)
        self.size = size
        self.packedSize = packedSize
        self.modified = modified
        self.isHidden = isHidden ?? name.hasPrefix(".")
        self.posixPermissions = posixPermissions
        self.linkTarget = linkTarget
        self.isEncrypted = isEncrypted
    }

    /// Lowercased extension without the dot; empty for directories and extension-less names.
    /// A leading dot alone (".zshrc") is a hidden-file marker, not an extension.
    public var fileExtension: String {
        guard !isDirectoryLike else { return "" }
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[name.index(after: dot)...]).lowercased()
    }

    /// Name without the extension shown in the separate Ext column.
    public var baseName: String {
        let ext = fileExtension
        return ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
    }

    /// `rwxr-xr-x` style string, with a leading type character (`d`, `l`, `-`).
    public var permissionsDescription: String {
        guard let mode = posixPermissions else { return "" }
        let type: Character = switch kind {
        case .directory, .package: "d"
        case .symlink: "l"
        case .file: "-"
        }
        var result = String(type)
        let symbols: [Character] = ["r", "w", "x"]
        for shift in stride(from: 8, through: 0, by: -1) {
            result.append(mode & (1 << UInt16(shift)) != 0 ? symbols[(8 - shift) % 3] : "-")
        }
        return result
    }
}
