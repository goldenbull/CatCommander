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

    init(registry: ProviderRegistry, router: CommandRouter) {
        self.registry = registry
        self.router = router
        self.quickAccess = QuickAccessModel(registry: registry)
    }

    func apply(_ config: AppConfig) {
        keymap = config.keymap
        quickAccess.configuredItems = config.quickAccess
    }

    /// "Cmd+Shift+B" style hint for tooltips.
    func shortcutHint(for command: Command) -> String {
        keymap.primaryChord(for: command).map { " (\($0))" } ?? ""
    }
}
