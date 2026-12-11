import AppKit

/// TC's drive bar, across the top of the window: one small button per commonly used folder.
/// A click opens it in the active panel.
@MainActor
final class QuickAccessBar: NSView {
    private let stack = NSStackView()
    private let scrollView = NSScrollView()
    var onSelect: ((QuickAccessModel.Entry) -> Void)?
    private var entries: [QuickAccessModel.Entry] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        stack.orientation = .horizontal
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let clip = FlippedClipView()
        scrollView.contentView = clip
        scrollView.documentView = stack
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.topAnchor.constraint(equalTo: clip.topAnchor),
            stack.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(entries: [QuickAccessModel.Entry]) {
        self.entries = entries
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, entry) in entries.enumerated() {
            let button = NSButton(title: entry.name, image: NSImage(systemSymbolName: entry.symbol, accessibilityDescription: nil) ?? NSImage(),
                                  target: self, action: #selector(clicked(_:)))
            button.bezelStyle = .accessoryBarAction
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            button.imagePosition = .imageLeading
            button.refusesFirstResponder = true
            button.tag = index
            button.toolTip = entry.path
            stack.addArrangedSubview(button)
        }
    }

    @objc private func clicked(_ sender: NSButton) {
        guard entries.indices.contains(sender.tag) else { return }
        onSelect?(entries[sender.tag])
    }
}

final class FlippedClipView: NSClipView {
    override var isFlipped: Bool { true }
}
