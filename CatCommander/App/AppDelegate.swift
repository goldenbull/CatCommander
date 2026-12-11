import AppKit
import CatCore

/// Composition root: creates the shared services and wires config → keymap → menus/dispatcher.
/// Also the app-level link of the command chain (config commands).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, CommandHandler {
    let registry = ProviderRegistry()
    let configManager = ConfigManager(location: .resolve())
    let router = CommandRouter()
    private(set) lazy var keyDispatcher = KeyDispatcher(keymap: Keymap(), router: router)
    private var mainWindowController: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.app.info("CatCommander starting, config at \(self.configManager.location.configFile.path, privacy: .public)")
        router.appHandler = self
        (NSApp as? CatApplication)?.keyDispatcher = keyDispatcher
        // Ctrl+Tab would otherwise cycle native window tabs.
        NSWindow.allowsAutomaticWindowTabbing = false

        let controller = MainWindowController(services: self)
        mainWindowController = controller
        router.windowHandler = controller
        keyDispatcher.mainWindow = controller.window

        configManager.onNotice = { [weak controller] message in controller?.showNotice(message) }
        configManager.onChange = { [weak self] config in self?.apply(config) }
        configManager.start()

        controller.showWindow(nil)
        NSApp.activate()
    }

    private func apply(_ config: AppConfig) {
        let keymap = config.keymap
        keyDispatcher.keymap = keymap
        NSApp.mainMenu = MenuBuilder.build(keymap: keymap, router: router)
        mainWindowController?.apply(config: config, keymap: keymap)
    }

    // Single-window app in the Total Commander tradition: closing the main window quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    // MARK: - CommandHandler (app level)

    func canPerform(_ command: Command) -> Bool {
        command == .openConfigFile || command == .reloadConfig
    }

    func perform(_ command: Command) -> Bool {
        switch command {
        case .openConfigFile: configManager.openConfigFile()
        case .reloadConfig: configManager.reload(reason: "menu")
        default: return false
        }
        return true
    }
}
