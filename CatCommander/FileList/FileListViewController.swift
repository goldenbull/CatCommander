import AppKit
import CatCore

@MainActor
protocol FileListDelegate: AnyObject {
    func fileListOpenInNewTab(_ location: ResourceRef)
}

/// Shows the active tab of one panel. One instance per panel, shared by all of its tabs:
/// switching tabs saves this view's state into the old TabModel and restores the new one's.
///
/// Placeholder until the outline-based list lands (M4): shows the item count only.
@MainActor
final class FileListViewController: NSViewController, CommandHandler {
    weak var delegate: FileListDelegate?
    private let label = NSTextField(labelWithString: "")

    var tab: TabModel? {
        didSet { reloadFromTab() }
    }

    override func loadView() {
        let view = FocusableView()
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        self.view = view
    }

    var focusTarget: NSView { view }

    func focus() {
        view.window?.makeFirstResponder(focusTarget)
    }

    func tabDidChange(_ change: TabModel.Change) {
        reloadFromTab()
    }

    private func reloadFromTab() {
        guard isViewLoaded, let tab else { return }
        label.stringValue = "\(tab.visibleEntries.count) items in \(tab.address)"
    }

    var currentEntry: ListingEntry? { nil }

    func canPerform(_ command: Command) -> Bool { false }
    func perform(_ command: Command) -> Bool { false }
}

/// Plain view that can hold keyboard focus (placeholder for the file list).
final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}
