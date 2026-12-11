import Foundation

/// Browses one namespace: the local disk, one archive, later an SFTP session. Async throughout,
/// because remote and archive providers genuinely need it.
///
/// Optional abilities (extracting entries, mutation, ...) are separate protocols, so a read-only
/// provider never has to implement methods that merely throw.
public protocol FileSystemProvider: AnyObject, Sendable {
    /// Identity of the namespace - two provider objects with the same id browse the same thing.
    var id: String { get }
    var displayName: String { get }
    /// Whether visited locations go into navigation history (re-resolvable by address).
    var tracksHistory: Bool { get }
    var supportsTreeMode: Bool { get }

    func list(_ path: String) async throws -> [FileItem]

    /// Parent location inside this provider; nil at the provider's root.
    func parentPath(of path: String) -> String?

    /// Where "go to parent" leads from this provider's root - an archive returns its containing
    /// directory on the backing provider, selecting the archive file. Nil for the local disk.
    var exitTarget: BackNavigation? { get }

    /// The address-bar form of a location, resolvable by `ProviderRegistry.resolve(address:)`.
    func externalAddress(for path: String) -> String

    /// The real OS file for a path, when there is one (for opening, icons, Finder).
    func localURL(for path: String) -> URL?
}

public extension FileSystemProvider {
    var tracksHistory: Bool { true }
    var supportsTreeMode: Bool { true }
    var exitTarget: BackNavigation? { nil }
    func parentPath(of path: String) -> String? { VirtualPath.parent(of: path) }
    func localURL(for path: String) -> URL? { nil }
}

/// Providers whose entries can be materialized as local files (archives extract to a temp dir).
public protocol ExtractingProvider: FileSystemProvider {
    /// Extracts a file entry and returns the local copy.
    func extractToTemporaryFile(_ path: String) async throws -> URL
}

/// Provider plus provider-local path: a resource's identity across providers.
public struct ResourceRef: Sendable, Hashable, CustomStringConvertible {
    public let provider: any FileSystemProvider
    public let path: String

    public init(_ provider: any FileSystemProvider, _ path: String) {
        self.provider = provider
        self.path = path
    }

    public static func == (lhs: ResourceRef, rhs: ResourceRef) -> Bool {
        lhs.provider.id == rhs.provider.id && lhs.path == rhs.path
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(provider.id)
        hasher.combine(path)
    }

    public var externalAddress: String { provider.externalAddress(for: path) }
    public var name: String { VirtualPath.lastComponent(path) }
    public var localURL: URL? { provider.localURL(for: path) }
    public var description: String { externalAddress }
}

/// Result of "go back up": where to navigate, and which item to put the cursor on there.
public struct BackNavigation: Sendable, Hashable {
    public let target: ResourceRef
    public let select: ResourceRef?

    public init(target: ResourceRef, select: ResourceRef?) {
        self.target = target
        self.select = select
    }
}

public enum FileSystemError: LocalizedError, Equatable {
    case notFound(String)
    case notADirectory(String)
    case accessDenied(String)
    case unsupported(String)
    case passwordRequired(String)
    case wrongPassword(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notFound(let path): "Not found: \(path)"
        case .notADirectory(let path): "Not a directory: \(path)"
        case .accessDenied(let path): "Access denied: \(path)"
        case .unsupported(let message): message
        case .passwordRequired(let path): "A password is required for \(path)"
        case .wrongPassword(let path): "Wrong password for \(path)"
        case .failed(let message): message
        }
    }
}
