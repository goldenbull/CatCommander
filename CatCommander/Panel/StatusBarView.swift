import AppKit
import CatCore

/// One line under the file list: marked/total counts and sizes, free space, scan progress.
@MainActor
final class StatusBarView: NSView {
    private let left = NSTextField(labelWithString: "")
    private let right = NSTextField(labelWithString: "")
    private let hintButton = NSButton()
    private var hintAction: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        for label in [left, right] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        right.alignment = .right
        right.setContentCompressionResistancePriority(.required, for: .horizontal)

        hintButton.bezelStyle = .accessoryBarAction
        hintButton.controlSize = .small
        hintButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hintButton.image = NSImage(systemSymbolName: "keyboard.badge.exclamationmark", accessibilityDescription: nil)
        hintButton.imagePosition = .imageLeading
        hintButton.contentTintColor = .systemOrange
        hintButton.refusesFirstResponder = true
        hintButton.isHidden = true
        hintButton.target = self
        hintButton.action = #selector(hintClicked)
        hintButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hintButton)

        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            hintButton.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 8),
            hintButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.leadingAnchor.constraint(equalTo: hintButton.trailingAnchor, constant: 8),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(tab: TabModel, marked: EntrySummary) {
        let total = tab.summary
        var text = "\(Self.size(marked.bytes)) / \(Self.size(total.bytes)) in \(marked.files) / \(total.files) files, "
            + "\(marked.folders) / \(total.folders) folders"
        if tab.isExpanded {
            text = (tab.isLoading ? "Scanning… " : "") + "\(total.files + total.folders) items · " + text
        }
        left.stringValue = text
        right.stringValue = Self.freeSpace(for: tab.location) ?? ""
    }

    /// A persistent hint (e.g. system shortcuts unavailable); clicking it runs `action`.
    func showHint(_ text: String?, tooltip: String? = nil, action: (() -> Void)? = nil) {
        hintButton.title = text ?? ""
        hintButton.toolTip = tooltip
        hintButton.isHidden = text == nil
        hintAction = action
    }

    @objc private func hintClicked() { hintAction?() }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func freeSpace(for location: ResourceRef?) -> String? {
        guard let url = location?.localURL,
              let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return "\(size(free)) free"
    }
}
