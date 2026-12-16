import AppKit
import CatCore

/// Shared, app-wide services handed to windows and panels.
@MainActor
final class AppServices: TabServices {
    let registry: ProviderRegistry
    let quickAccess: QuickAccessModel
    /// Recent Folders (Opt+H), one list for every panel and tab, kept between launches.
    let recentFolders: RecentFolders
    private static let recentFoldersKey = "RecentFolders"
    /// The user's own folders in the Favorites menu (Cmd+D), saved in favorites.json.
    private(set) var favorites = FavoriteFolders()
    private let favoritesFile = ConfigLocation.resolve().directory.appending(path: "favorites.json")
    let router: CommandRouter
    private(set) var keymap = Keymap()
    /// `terminal:` from config.yaml; nil = Terminal.
    private(set) var terminalApp: String?
    /// Shows a non-blocking message in the main window.
    var notify: (String) -> Void = { _ in }
    /// Asks the user for a password (name of the encrypted item, whether the last one was wrong).
    var askPassword: (String, Bool) async -> String? = { _, _ in nil }

    init(registry: ProviderRegistry, router: CommandRouter) {
        self.registry = registry
        self.router = router
        self.quickAccess = QuickAccessModel(registry: registry)
        recentFolders = RecentFolders(addresses: UserDefaults.standard.stringArray(forKey: Self.recentFoldersKey) ?? [])
        recentFolders.onChange = { UserDefaults.standard.set($0, forKey: Self.recentFoldersKey) }
        do {
            favorites = try FavoriteFolders.load(from: favoritesFile)
        } catch {
            Log.config.error("Cannot read \(self.favoritesFile.path(percentEncoded: false), privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Adds or removes a favorite folder and saves the list.
    func setFavorite(_ location: ResourceRef, included: Bool) {
        let address = location.externalAddress
        var updated = favorites
        if included {
            // An archive's root ("a.zip!/") is named after the archive.
            let bare = address.hasSuffix("!/") ? String(address.dropLast(2)) : address
            updated.add(address: address, name: VirtualPath.lastComponent(bare))
        } else {
            updated.remove(address: address)
        }
        guard updated != favorites else { return }
        do {
            try updated.save(to: favoritesFile)
            favorites = updated
        } catch {
            notify("Cannot save favorites: \(error.localizedDescription)")
        }
    }

    func apply(_ config: AppConfig) {
        keymap = config.keymap
        quickAccess.configuredItems = config.quickAccess
        terminalApp = config.terminal
    }

    /// Runs `attempt`, prompting for a password whenever it reports one is needed or wrong.
    /// Returns nil when the user cancels the prompt.
    func retryingWithPassword<T>(for name: String, _ attempt: (String?) async throws -> T) async throws -> T? {
        var password: String?
        while true {
            do {
                return try await attempt(password)
            } catch FileSystemError.passwordRequired, FileSystemError.wrongPassword {
                guard let entered = await askPassword(name, password != nil) else { return nil }
                password = entered
            }
        }
    }

    /// "Cmd+Shift+B" style hint for tooltips.
    func shortcutHint(for command: Command) -> String {
        keymap.primaryChord(for: command).map { " (\($0))" } ?? ""
    }
}
