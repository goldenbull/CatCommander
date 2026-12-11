import AppKit
import CatArchive7z
import CatArchiveZip
import CatCore

/// Composition root: creates the shared services and wires config → keymap → menus/dispatcher.
/// Also the app-level link of the command chain (config commands).
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, CommandHandler {
    let configManager = ConfigManager(location: .resolve())
    let router = CommandRouter()
    private(set) lazy var services = AppServices(registry: ProviderRegistry(), router: router)
    private(set) lazy var keyDispatcher = KeyDispatcher(keymap: Keymap(), router: router)
    private(set) lazy var systemKeys = SystemKeyInterceptor(dispatcher: keyDispatcher)
    private var mainWindowController: MainWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.app.info("CatCommander starting, config at \(self.configManager.location.configFile.path, privacy: .public)")
        router.appHandler = self
        // Container formats, registered at compile time (decision H).
        services.registry.register(ZipPlugin())
        services.registry.register(SevenZipPlugin())
        (NSApp as? CatApplication)?.keyDispatcher = keyDispatcher
        // Ctrl+Tab would otherwise cycle native window tabs.
        NSWindow.allowsAutomaticWindowTabbing = false

        let controller = MainWindowController(services: services)
        mainWindowController = controller
        router.windowHandler = controller
        keyDispatcher.mainWindow = controller.window
        services.notify = { [weak controller] message in controller?.showNotice(message) }
        services.askPassword = { [weak controller] name, wrong in
            await PasswordPrompt.ask(for: name, wrongPassword: wrong, in: controller?.window)
        }

        systemKeys.onStateChange = { [weak self, weak controller] state in
            controller?.showInterceptionHint(state == .needsPermission) { self?.systemKeys.explainAndRequestPermission() }
        }

        // Loads config.yaml and applies it (keymap, menus, quick access, level-2 interception)
        // through onChange.
        configManager.onChange = { [weak self] config in self?.apply(config) }
        configManager.onNotice = { [weak self] message in self?.services.notify(message) }
        configManager.start()

        controller.showWindow(nil)
        NSApp.activate()
    }

    private func apply(_ config: AppConfig) {
        services.apply(config)
        keyDispatcher.keymap = services.keymap
        NSApp.mainMenu = MenuBuilder.build(keymap: services.keymap, router: router)
        mainWindowController?.apply(config: config, keymap: services.keymap)
        systemKeys.setEnabled(config.systemInterception)
    }

    // Single-window app in the Total Commander tradition: closing the main window quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        mainWindowController?.saveSession()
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
