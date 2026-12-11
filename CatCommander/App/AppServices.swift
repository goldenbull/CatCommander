import AppKit
import CatCore

/// Shared, app-wide services handed to windows and panels.
@MainActor
final class AppServices {
    let registry: ProviderRegistry
    let quickAccess: QuickAccessModel
    let router: CommandRouter
    private(set) var keymap = Keymap()
    /// Shows a non-blocking message in the main window.
    var notify: (String) -> Void = { _ in }
    /// Asks the user for a password (name of the encrypted item, whether the last one was wrong).
    var askPassword: (String, Bool) async -> String? = { _, _ in nil }

    init(registry: ProviderRegistry, router: CommandRouter) {
        self.registry = registry
        self.router = router
        self.quickAccess = QuickAccessModel(registry: registry)
    }

    func apply(_ config: AppConfig) {
        keymap = config.keymap
        quickAccess.configuredItems = config.quickAccess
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
