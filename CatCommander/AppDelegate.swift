import AppKit
import CatCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var mainWindowController: MainWindowController?
    let configLocation = ConfigLocation.resolve()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.app.info("CatCommander starting, config at \(self.configLocation.configFile.path, privacy: .public)")
        do {
            try configLocation.ensureDirectoryExists()
        } catch {
            Log.config.error("Cannot create config directory: \(error.localizedDescription, privacy: .public)")
        }

        let controller = MainWindowController()
        controller.showWindow(nil)
        mainWindowController = controller
        NSApp.activate()
    }

    // Single-window app in the Total Commander tradition: closing the main window quits.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }
}
