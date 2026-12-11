import Foundation

/// Something that can present a local file as a browsable namespace (an archive, later a
/// Mach-O binary, ...). Implemented by the container-plugin layer.
public protocol ContainerOpener: Sendable {
    /// Cheap check (extension and/or header bytes) whether `file` is one of ours.
    func canOpen(_ file: URL) -> Bool
    /// Opens `file`; throws `FileSystemError.passwordRequired` when a password is needed.
    func open(_ file: URL, password: String?) async throws -> any FileSystemProvider
}

/// A typed address resolved to a location, plus the item to select when the address named a file.
public struct ResolvedAddress: Sendable {
    public let location: ResourceRef
    public let select: ResourceRef?
}

/// Turns address-bar strings into provider locations and decides how items are entered.
///
/// Container addresses use `!/` after the container file: `/tmp/a.zip!/docs/readme.txt`.
/// Opened containers are cached per file (keyed by path and modification date), so leaving and
/// re-entering an archive reuses the parsed index and keeps provider identity stable.
public final class ProviderRegistry: @unchecked Sendable {
    public let local: LocalFileSystemProvider
    private let lock = NSLock()
    private var openers: [any ContainerOpener] = []
    private var containerCache: [String: (modified: Date?, provider: any FileSystemProvider)] = [:]

    public init(local: LocalFileSystemProvider = .shared) {
        self.local = local
    }

    public func register(_ opener: any ContainerOpener) {
        lock.withLock { openers.append(opener) }
    }

    public var homeDirectory: ResourceRef {
        ResourceRef(local, FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
            .trimmingSuffix("/"))
    }

    /// Whether a local file would be entered as a container (archive) rather than opened.
    public func isContainer(_ item: FileItem, in provider: any FileSystemProvider) -> Bool {
        guard !item.isDirectoryLike, let url = provider.localURL(for: item.path) else { return false }
        return opener(for: url) != nil
    }

    /// The location reached by entering `item` (TC's Ctrl+PgDn): a package's contents, a
    /// container's root, or nil when the item cannot be entered.
    public func enterTarget(
        for item: FileItem,
        in provider: any FileSystemProvider,
        password: String? = nil
    ) async throws -> ResourceRef? {
        if item.isDirectoryLike || item.kind == .package {
            return ResourceRef(provider, item.path)
        }
        guard let url = provider.localURL(for: item.path), let opener = opener(for: url) else { return nil }
        let container = try await openContainer(url, with: opener, password: password)
        return ResourceRef(container, VirtualPath.root)
    }

    /// Resolves `~`, relative components, plain local paths (a file resolves to its directory with
    /// the file selected) and `container!/inner` addresses.
    public func resolve(address rawAddress: String, password: String? = nil) async throws -> ResolvedAddress {
        let address = Self.expandTilde(rawAddress.trimmingCharacters(in: .whitespacesAndNewlines))
        guard address.hasPrefix("/") else { throw FileSystemError.notFound(rawAddress) }

        if let marker = address.range(of: "!/") ?? (address.hasSuffix("!") ? address.range(of: "!", options: .backwards) : nil) {
            let filePath = VirtualPath.normalize(String(address[..<marker.lowerBound]))
            let inner = VirtualPath.normalize(String(address[marker.upperBound...]))
            let url = URL(filePath: filePath)
            guard let opener = opener(for: url) else { throw FileSystemError.unsupported("Not a supported container: \(filePath)") }
            let container = try await openContainer(url, with: opener, password: password)
            return try await resolveInside(container, path: inner)
        }

        let path = VirtualPath.normalize(address)
        let item = try local.item(at: path)
        if item.isDirectoryLike || item.kind == .package {
            return ResolvedAddress(location: ResourceRef(local, path), select: nil)
        }
        let parent = VirtualPath.parent(of: path) ?? VirtualPath.root
        return ResolvedAddress(location: ResourceRef(local, parent), select: ResourceRef(local, path))
    }

    private func resolveInside(_ provider: any FileSystemProvider, path: String) async throws -> ResolvedAddress {
        if path == VirtualPath.root {
            return ResolvedAddress(location: ResourceRef(provider, path), select: nil)
        }
        let parent = provider.parentPath(of: path) ?? VirtualPath.root
        let siblings = try await provider.list(parent)
        guard let item = siblings.first(where: { $0.path == path }) else { throw FileSystemError.notFound(path) }
        if item.isDirectoryLike {
            return ResolvedAddress(location: ResourceRef(provider, path), select: nil)
        }
        return ResolvedAddress(location: ResourceRef(provider, parent), select: ResourceRef(provider, path))
    }

    private func opener(for url: URL) -> (any ContainerOpener)? {
        let candidates = lock.withLock { openers }
        return candidates.first { $0.canOpen(url) }
    }

    private func openContainer(
        _ url: URL,
        with opener: any ContainerOpener,
        password: String?
    ) async throws -> any FileSystemProvider {
        let key = url.path(percentEncoded: false)
        let modified = (try? FileManager.default.attributesOfItem(atPath: key))?[.modificationDate] as? Date
        if let cached = lock.withLock({ containerCache[key] }), cached.modified == modified {
            return cached.provider
        }
        let provider = try await opener.open(url, password: password)
        lock.withLock { containerCache[key] = (modified, provider) }
        return provider
    }

    static func expandTilde(_ address: String) -> String {
        guard address == "~" || address.hasPrefix("~/") else { return address }
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false).trimmingSuffix("/")
        return home + address.dropFirst()
    }
}

extension String {
    func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) && count > suffix.count ? String(dropLast(suffix.count)) : self
    }
}
