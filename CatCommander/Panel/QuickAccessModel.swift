import AppKit
import CatCore

/// The commonly used folders: the window's quick-access bar (TC's drive bar) and the top of the
/// Favorites menu. Configured or default folders, followed by every mounted volume. Refreshes
/// itself on mount/unmount.
@MainActor
final class QuickAccessModel {
    struct Entry: Equatable {
        let name: String
        let path: String
        let symbol: String
    }

    private let registry: ProviderRegistry
    private(set) var entries: [Entry] = []
    var onChange: (() -> Void)?

    /// From `quickAccess:` in config.yaml; nil = defaults.
    var configuredItems: [QuickAccessItem]? {
        didSet { if oldValue != configuredItems { rebuild() } }
    }

    init(registry: ProviderRegistry) {
        self.registry = registry
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rebuild() }
            }
        }
        rebuild()
    }

    func rebuild() {
        let home = registry.homeDirectory.path
        let folders: [Entry]
        if let configuredItems {
            folders = configuredItems.map { item in
                let path = item.path == "~" ? home : item.path.hasPrefix("~/") ? home + item.path.dropFirst() : item.path
                return Entry(name: item.name, path: path, symbol: "folder")
            }
        } else {
            folders = [
                Entry(name: "Home", path: home, symbol: "house"),
                Entry(name: "Desktop", path: home + "/Desktop", symbol: "menubar.dock.rectangle"),
                Entry(name: "Documents", path: home + "/Documents", symbol: "doc"),
                Entry(name: "Downloads", path: home + "/Downloads", symbol: "arrow.down.circle"),
                Entry(name: "Applications", path: "/Applications", symbol: "square.grid.2x2"),
                Entry(name: Self.bootVolumeName(), path: "/", symbol: "internaldrive"),
                // macOS mounts network shares (smb, afp, nfs) under /Volumes, next to the disks.
                Entry(name: "Network", path: "/Volumes", symbol: "network"),
            ]
        }
        let updated = folders + Self.mountedVolumes()
        if updated != entries {
            entries = updated
            onChange?()
        }
    }

    private static func bootVolumeName() -> String {
        (try? URL(filePath: "/").resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? "/"
    }

    private static func mountedVolumes() -> [Entry] {
        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsRootFileSystemKey, .volumeIsLocalKey, .volumeIsRemovableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.volumeIsRootFileSystem != true else { return nil }
            let path = url.path(percentEncoded: false)
            guard path.hasPrefix("/Volumes/") else { return nil }
            let symbol = values.volumeIsLocal == false ? "server.rack" : values.volumeIsRemovable == true ? "externaldrive" : "externaldrive.fill"
            return Entry(name: values.volumeLocalizedName ?? url.lastPathComponent, path: path.trimmingSuffix("/"), symbol: symbol)
        }
    }
}

extension String {
    func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) && count > suffix.count ? String(dropLast(suffix.count)) : self
    }
}
