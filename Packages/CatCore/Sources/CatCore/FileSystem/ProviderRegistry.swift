import Foundation

/// Something that can present a file as a browsable namespace (an archive, later a Mach-O
/// binary, ...). `ArchiveContainerOpener` adapts format plugins to this.
public protocol ContainerOpener: Sendable {
    /// Cheap name-only check, used for entries inside other containers (no local file yet).
    func handles(fileName: String) -> Bool
    /// Name plus header check on a real file.
    func canOpen(_ file: URL) -> Bool
    /// Opens `file`, which is the local copy of `backing`. Throws `FileSystemError.passwordRequired`
    /// when a password is needed.
    func open(_ file: URL, backing: ResourceRef, password: String?) async throws -> any FileSystemProvider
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
/// re-entering an archive reuses the parsed index and keeps provider identity stable. Only the
/// most recently used ones stay; tabs showing an archive keep their own reference to it.
public final class ProviderRegistry: @unchecked Sendable {
    public let local: LocalFileSystemProvider
    private let lock = NSLock()
    private var openers: [any ContainerOpener] = []
    private var writers: [any ArchiveFormatWriter] = []
    private var containerCache: [String: (modified: Date?, provider: any FileSystemProvider)] = [:]
    /// Cache keys, least recently used first.
    private var containerUse: [String] = []
    static let maxCachedContainers = 16
    /// Session-only password cache, keyed by container address (later: the keychain).
    private var passwords: [String: String] = [:]

    public init(local: LocalFileSystemProvider = .shared) {
        self.local = local
    }

    public func register(_ opener: any ContainerOpener) {
        lock.withLock { openers.append(opener) }
    }

    /// Registers a format for browsing and, when it can write archives, for Compress.
    public func register(_ plugin: any ContainerFormatPlugin) {
        register(ArchiveContainerOpener(plugin))
        if let writer = plugin as? any ArchiveFormatWriter { register(writer: writer) }
    }

    public func register(writer: any ArchiveFormatWriter) {
        lock.withLock { writers.append(writer) }
    }

    /// Formats Compress can create, in registration order.
    public var archiveWriters: [any ArchiveFormatWriter] { lock.withLock { writers } }

    public var homeDirectory: ResourceRef {
        local.ref(FileManager.default.homeDirectoryForCurrentUser)
    }

    /// Whether a file would be entered as a container (archive) rather than opened.
    public func isContainer(_ item: FileItem, in provider: any FileSystemProvider) -> Bool {
        guard !item.isDirectoryLike, item.kind != .package else { return false }
        if let url = provider.localURL(for: item.path) { return opener(for: url) != nil }
        return provider is any ExtractingProvider && opener(forName: item.name) != nil
    }

    /// The location reached by entering `item` (TC's Ctrl+PgDn): a package's contents, a
    /// container's root, or nil when the item cannot be entered. Containers inside containers
    /// are extracted to a temporary file first.
    public func enterTarget(
        for item: FileItem,
        in provider: any FileSystemProvider,
        password: String? = nil
    ) async throws -> ResourceRef? {
        if item.isDirectoryLike || item.kind == .package {
            return ResourceRef(provider, item.path)
        }
        guard let container = try await openContainer(ResourceRef(provider, item.path), password: password) else { return nil }
        return ResourceRef(container, VirtualPath.root)
    }

    /// Remembers a password for a container address for the rest of the session.
    public func rememberPassword(_ password: String, for address: String) {
        lock.withLock { passwords[address] = password }
    }

    public func rememberedPassword(for address: String) -> String? {
        lock.withLock { passwords[address] }
    }

    /// Resolves `~`, relative components, plain local paths (a file resolves to its directory with
    /// the file selected) and `container!/inner` addresses.
    public func resolve(address rawAddress: String, password: String? = nil) async throws -> ResolvedAddress {
        var address = Self.expandTilde(rawAddress.trimmingCharacters(in: .whitespacesAndNewlines))
        guard address.hasPrefix("/") else { throw FileSystemError.notFound(rawAddress) }
        if address.hasSuffix("!") { address += "/" }

        // `outer.zip!/dir/inner.7z!/path`: open each container in turn.
        let parts = address.components(separatedBy: "!/")
        if parts.count > 1 {
            var current = ResourceRef(local, VirtualPath.normalize(parts[0]))
            for part in parts.dropFirst() {
                guard let container = try await openContainer(current, password: password) else {
                    throw FileSystemError.unsupported("Not a supported container: \(current.externalAddress)")
                }
                current = ResourceRef(container, VirtualPath.normalize("/" + part))
            }
            return try await resolveInside(current.provider, path: current.path)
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

    private func opener(forName name: String) -> (any ContainerOpener)? {
        let candidates = lock.withLock { openers }
        return candidates.first { $0.handles(fileName: name) }
    }

    /// Opens (or reuses) the container stored at `file`; nil when no plugin handles it.
    /// Uses the session's remembered password when none is given, and remembers one that works.
    private func openContainer(_ file: ResourceRef, password: String?) async throws -> (any FileSystemProvider)? {
        let key = file.externalAddress
        let localURL = file.localURL
        let modified = localURL.flatMap {
            (try? FileManager.default.attributesOfItem(atPath: $0.path(percentEncoded: false)))?[.modificationDate] as? Date
        }
        let cached = lock.withLock { () -> (any FileSystemProvider)? in
            guard let entry = containerCache[key], entry.modified == modified else { return nil }
            noteUse(of: key)
            return entry.provider
        }
        if let cached { return cached }

        let format: any ContainerOpener
        let url: URL
        if let localURL {
            guard let match = opener(for: localURL) else { return nil }
            format = match
            url = localURL
        } else if let extracting = file.provider as? any ExtractingProvider, let match = opener(forName: file.name) {
            format = match
            url = try await extracting.extractToTemporaryFile(file.path)
        } else {
            return nil
        }

        let effectivePassword = password ?? rememberedPassword(for: key)
        let provider = try await format.open(url, backing: file, password: effectivePassword)
        lock.withLock {
            containerCache[key] = (modified, provider)
            noteUse(of: key)
            while containerUse.count > Self.maxCachedContainers {
                containerCache[containerUse.removeFirst()] = nil
            }
            if let password { passwords[key] = password }
        }
        return provider
    }

    /// Call with `lock` held.
    private func noteUse(of key: String) {
        containerUse.removeAll { $0 == key }
        containerUse.append(key)
    }

    /// How many opened containers are cached (for tests).
    var cachedContainerCount: Int { lock.withLock { containerCache.count } }

    static func expandTilde(_ address: String) -> String {
        guard address == "~" || address.hasPrefix("~/") else { return address }
        let home = LocalFileSystemProvider.path(of: FileManager.default.homeDirectoryForCurrentUser)
        return home + address.dropFirst()
    }
}

extension String {
    func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) && count > suffix.count ? String(dropLast(suffix.count)) : self
    }
}
