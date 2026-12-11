import AppKit
import CatCore

/// The quick filter's text box under the file list: a `.*` toggle for regular expressions, the
/// text, and a "12 of 340" count. Hidden while no filter is set and the user isn't typing one.
@MainActor
final class FilterBarView: NSView {
    let field = NSTextField()
    private let icon = NSImageView()
    private let modeButton = NSButton(title: ".*", target: nil, action: nil)
    private let count = NSTextField(labelWithString: "")
    var onToggleMode: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        icon.image = NSImage(systemSymbolName: "line.3.horizontal.decrease.circle", accessibilityDescription: "Filter")
        icon.contentTintColor = .secondaryLabelColor
        icon.translatesAutoresizingMaskIntoConstraints = false

        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.bezelStyle = .roundedBezel
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.translatesAutoresizingMaskIntoConstraints = false

        modeButton.setButtonType(.pushOnPushOff)
        modeButton.bezelStyle = .accessoryBarAction
        modeButton.controlSize = .small
        modeButton.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        // Clicking it must not take the keyboard from the filter text.
        modeButton.refusesFirstResponder = true
        modeButton.target = self
        modeButton.action = #selector(modeClicked)
        modeButton.translatesAutoresizingMaskIntoConstraints = false

        count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.alignment = .right
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        count.setContentHuggingPriority(.required, for: .horizontal)
        count.translatesAutoresizingMaskIntoConstraints = false

        for view in [icon, modeButton, field, count] { addSubview(view) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            modeButton.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            modeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.leadingAnchor.constraint(equalTo: modeButton.trailingAnchor, constant: 4),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            count.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 8),
            count.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            count.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    var isEditing: Bool { field.currentEditor() != nil }

    func showCount(shown: Int, total: Int) {
        count.stringValue = "\(shown) of \(total)"
    }

    /// The `.*` state, and the text in red while a regular expression doesn't compile (the list
    /// keeps the last valid result meanwhile).
    func show(mode: NameFilter.Mode, error: String?) {
        let regex = mode == .regex
        modeButton.state = regex ? .on : .off
        modeButton.toolTip = regex
            ? "Regular expression (click for words)"
            : "Words: names containing all of them (click for regular expression)"
        field.placeholderString = regex ? "Regular expression, e.g. \\.(jpe?g|png)$" : "Words, separated by spaces"
        field.textColor = error == nil ? .controlTextColor : .systemRed
        field.toolTip = error
    }

    @objc private func modeClicked() { onToggleMode?() }
}
