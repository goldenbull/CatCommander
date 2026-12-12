import AppKit

/// A strip across the top of the window for a problem that lasts until the user acts, such as
/// system shortcuts lacking the Accessibility permission. Unlike `NoticeBanner` it stays until
/// hidden in code, and its button fixes the problem.
@MainActor
final class WarningBar: NSView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let button = NSButton(title: "", target: nil, action: nil)
    private let separator = NSBox()
    private var action: (() -> Void)?
    private lazy var height = heightAnchor.constraint(equalToConstant: 0)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.18).cgColor

        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Warning")
        icon.contentTintColor = .systemOrange
        icon.symbolConfiguration = .init(pointSize: 14, weight: .medium)
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.bezelStyle = .push
        button.controlSize = .small
        button.refusesFirstResponder = true
        button.target = self
        button.action = #selector(buttonClicked)
        separator.boxType = .separator

        for view in [icon, label, button, separator] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            height,
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            // Right after the text; the text truncates first when the window is narrow.
            button.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 12),
            button.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        isHidden = true
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows `message` with a button titled `buttonTitle` that runs `action`; nil hides the bar.
    func show(_ message: String?, buttonTitle: String = "", toolTip: String? = nil, action: (() -> Void)? = nil) {
        label.stringValue = message ?? ""
        label.toolTip = toolTip
        button.title = buttonTitle
        self.action = action
        isHidden = message == nil
        height.constant = message == nil ? 0 : 32
    }

    @objc private func buttonClicked() { action?() }
}
