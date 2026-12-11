import AppKit

/// The panel's tab strip. Tabs are only data (see TabModel); this view just shows titles and
/// reports clicks.
@MainActor
final class TabBarView: NSView {
    struct Item: Equatable {
        let id: UUID
        let title: String
        let tooltip: String
    }

    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onNewTab: (() -> Void)?

    private let stack = NSStackView()
    private let addButton = NSButton()
    private var items: [Item] = []
    private var activeID: UUID?

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.orientation = .horizontal
        stack.spacing = 1
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New Tab")
        addButton.bezelStyle = .accessoryBarAction
        addButton.isBordered = false
        addButton.refusesFirstResponder = true
        addButton.target = self
        addButton.action = #selector(addTab)
        addButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(addButton)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            addButton.leadingAnchor.constraint(equalTo: stack.trailingAnchor, constant: 4),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
            heightAnchor.constraint(equalToConstant: 24),
        ])
        stack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(items: [Item], activeID: UUID?) {
        guard items != self.items || activeID != self.activeID else { return }
        self.items = items
        self.activeID = activeID
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for item in items {
            let tab = TabButtonView(item: item, isActive: item.id == activeID, canClose: items.count > 1)
            tab.onSelect = { [weak self] in self?.onSelect?(item.id) }
            tab.onClose = { [weak self] in self?.onClose?(item.id) }
            stack.addArrangedSubview(tab)
        }
    }

    @objc private func addTab() { onNewTab?() }
}

/// One tab header: title plus a close button; middle-click closes.
@MainActor
private final class TabButtonView: NSView {
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    private let isActive: Bool

    init(item: TabBarView.Item, isActive: Bool, canClose: Bool) {
        self.isActive = isActive
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 4
        toolTip = item.tooltip

        let label = NSTextField(labelWithString: item.title)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: isActive ? .semibold : .regular)
        label.lineBreakMode = .byTruncatingMiddle
        label.textColor = isActive ? .labelColor : .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")!, target: nil, action: nil)
        close.isBordered = false
        close.controlSize = .mini
        close.imageScaling = .scaleProportionallyDown
        close.refusesFirstResponder = true
        close.isHidden = !canClose
        close.target = self
        close.action = #selector(closeClicked)
        close.translatesAutoresizingMaskIntoConstraints = false
        addSubview(close)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 4),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            close.centerYAnchor.constraint(equalTo: centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 12),
            close.heightAnchor.constraint(equalToConstant: 12),
            heightAnchor.constraint(equalToConstant: 20),
            widthAnchor.constraint(lessThanOrEqualToConstant: 200),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func updateLayer() {
        layer?.backgroundColor = isActive
            ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
            : NSColor.quaternaryLabelColor.withAlphaComponent(0.08).cgColor
    }

    override var wantsUpdateLayer: Bool { true }

    override func mouseDown(with event: NSEvent) { onSelect?() }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { onClose?() }
    }

    @objc private func closeClicked() { onClose?() }
}
