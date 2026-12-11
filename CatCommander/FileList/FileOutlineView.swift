import AppKit
import CatCore

/// One row of the outline. A class because NSOutlineView identifies items by reference; tree mode
/// fills `children` lazily.
@MainActor
final class FileNode {
    let entry: ListingEntry
    /// nil = not loaded yet (tree mode); list mode never uses it.
    var children: [FileNode]?
    var isLoading = false
    /// The "Loading…" row; NSOutlineView needs the same object every time it asks.
    lazy var placeholder = LoadingNode()

    init(entry: ListingEntry) {
        self.entry = entry
    }

    /// Tree mode opens real directories only: packages stay files (decision F) and symlinked
    /// folders could loop.
    var canHaveChildren: Bool { entry.item.kind == .directory }
}

/// Placeholder child shown while a tree node loads.
@MainActor
final class LoadingNode {}

enum FileColumn: String, CaseIterable {
    case name, ext, size, modified, permissions, path

    var title: String {
        switch self {
        case .name: "Name"
        case .ext: "Ext"
        case .size: "Size"
        case .modified: "Modified"
        case .permissions: "Permissions"
        case .path: "Path"
        }
    }

    var sortKey: SortKey? {
        switch self {
        case .name: .name
        case .ext: .ext
        case .size: .size
        case .modified: .modified
        case .path: .path
        case .permissions: nil
        }
    }

    var width: CGFloat {
        switch self {
        case .name: 260
        case .ext: 50
        case .size: 80
        case .modified: 145
        case .permissions: 90
        case .path: 200
        }
    }

    var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }
}

/// The file list control. Keyboard commands arrive through the command chain; what's left
/// (arrows, type-to-select) is NSOutlineView's own behaviour.
final class FileOutlineView: NSOutlineView {
    /// Unbound printable keys (bound ones were taken by the key dispatcher already).
    var onTyping: ((NSEvent) -> Void)?

    override func keyDown(with event: NSEvent) {
        if let onTyping, Self.isTyping(event) {
            onTyping(event)
        } else {
            super.keyDown(with: event)
        }
    }

    /// Text input: no Cmd/Ctrl, and a character that isn't a control or function key.
    static func isTyping(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control]).isEmpty,
              let scalar = event.characters?.unicodeScalars.first else { return false }
        if CharacterSet.controlCharacters.contains(scalar) { return false }
        // NSUpArrowFunctionKey ... : the private-use range AppKit uses for special keys.
        return !(0xF700...0xF8FF).contains(scalar.value)
    }

    /// Right-clicking a row moves the cursor there first (TC behaviour), then shows the menu.
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, !selectedRowIndexes.contains(row) {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        window?.makeFirstResponder(self)
        return super.menu(for: event)
    }

    /// The panel's list is always the thing being typed at; don't draw a focus ring around it.
    override var focusRingType: NSFocusRingType {
        get { .none }
        set {}
    }
}

/// Cell with an optional icon and one label; colours reflect hidden/marked state.
final class FileCellView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private var isMarked = false
    private var isHiddenItem = false

    init(identifier: NSUserInterfaceItemIdentifier, showsIcon: Bool, alignment: NSTextAlignment, monospacedDigits: Bool) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.lineBreakMode = .byTruncatingMiddle
        label.alignment = alignment
        label.font = monospacedDigits ? .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular) : .systemFont(ofSize: NSFont.systemFontSize)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(label)
        textField = label

        if showsIcon {
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.translatesAutoresizingMaskIntoConstraints = false
            addSubview(icon)
            imageView = icon
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 4),
            ])
        } else {
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2).isActive = true
        }
        NSLayoutConstraint.activate([
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(text: String, image: NSImage?, marked: Bool, hidden: Bool, tooltip: String? = nil) {
        icon.image = image
        guard !isEditingName else { return }
        label.stringValue = text
        label.toolTip = tooltip
        icon.image = image
        isMarked = marked
        isHiddenItem = hidden
        applyColors()
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColors() }
    }

    var isEditingName: Bool { label.isEditable }

    /// Inline rename: the label becomes an editable field holding the full name.
    func beginEditing(name: String, delegate: NSTextFieldDelegate) {
        label.stringValue = name
        label.isEditable = true
        label.isSelectable = true
        label.drawsBackground = true
        label.backgroundColor = .textBackgroundColor
        label.lineBreakMode = .byClipping
        label.delegate = delegate
        applyColors()
    }

    func endEditing() {
        label.delegate = nil
        label.isEditable = false
        label.isSelectable = false
        label.drawsBackground = false
        label.lineBreakMode = .byTruncatingMiddle
        applyColors()
    }

    private func applyColors() {
        if isEditingName {
            label.textColor = .textColor
            label.alphaValue = 1
            return
        }
        let onCursor = backgroundStyle == .emphasized
        if isMarked {
            // Marked rows are red everywhere, the cursor row too (it keeps its blue background).
            label.textColor = .systemRed
        } else {
            label.textColor = onCursor ? .alternateSelectedControlTextColor : .labelColor
        }
        let alpha: CGFloat = isHiddenItem ? 0.5 : 1
        label.alphaValue = alpha
        icon.alphaValue = alpha
    }
}
