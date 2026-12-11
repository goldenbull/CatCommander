import AppKit
import CatCore

@MainActor
final class MainWindowController: NSWindowController, CommandHandler {
    private unowned let services: AppDelegate
    private let rootViewController = MainViewController()

    init(services: AppDelegate) {
        self.services = services
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "CatCommander"
        window.minSize = NSSize(width: 640, height: 400)
        window.contentViewController = rootViewController
        window.center()
        // Restores the last size/position on later launches (overrides the center() above).
        window.setFrameAutosaveName("MainWindow")
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func apply(config: AppConfig, keymap: Keymap) {}

    func showNotice(_ message: String) {
        rootViewController.banner.show(message)
    }

    // MARK: - CommandHandler

    func canPerform(_ command: Command) -> Bool { false }

    func perform(_ command: Command) -> Bool { false }
}

/// Placeholder content; the dual-panel layout replaces it.
@MainActor
final class MainViewController: NSViewController {
    let banner = NoticeBanner()

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        banner.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(banner)
        NSLayoutConstraint.activate([
            banner.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            banner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            banner.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
        ])
        view = root
    }
}
