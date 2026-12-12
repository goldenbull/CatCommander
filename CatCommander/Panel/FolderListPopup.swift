import AppKit
import Carbon.HIToolbox

/// A keyboard-first pick list in a popover, used for Favorites (Cmd+D). Looks like a menu
/// (sections, icons, a checkmark), but Up/Down wrap around from the last item to the first and
/// back, which an NSMenu can't do. Enter or a click picks, Esc closes, typing jumps to an item.
@MainActor
final class FolderListPopup: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSPopoverDelegate, KeyboardOwner {
    struct Item {
        let title: String
        let symbol: String
        var toolTip: String?
        var checked = false
        var enabled = true
        let action: () -> Void
    }

    enum Row {
        case item(Item)
        case separator
    }

    /// Closed without picking anything (Esc, a click outside).
    var onDismiss: (() -> Void)?

    private let rows: [Row]
    private let tableView = NSTableView()
    private var popover: NSPopover?
    private var picked = false

    private static let itemHeight: CGFloat = 24
    private static let separatorHeight: CGFloat = 11
    private static let maxHeight: CGFloat = 640
    private static let font = NSFont.menuFont(ofSize: 0)

    init(rows: [Row]) {
        self.rows = rows
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows the list under `rect` of `view`, the first item selected.
    func show(relativeTo rect: NSRect, of view: NSView) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = self
        popover.delegate = self
        self.popover = popover
        _ = self.view
        fitHeightToRows()
        // Every key comes here first while the list shows, whichever window AppKit thinks is
        // key; otherwise Enter and Esc would run the main window's Open and Unmark All.
        KeyDispatcher.current?.beginKeyboardOwnership(self)
        popover.show(relativeTo: rect, of: view, preferredEdge: view.isFlipped ? .maxY : .minY)
        if let first = rows.indices.first(where: isSelectable) { select(first) }
    }

    func popoverDidShow(_ notification: Notification) {
        view.window?.makeFirstResponder(tableView)
        // Measured again in its window, where the table's style padding is final.
        fitHeightToRows()
    }

    func handleKey(_ event: NSEvent) -> Bool {
        // Cmd shortcuts (Cmd+Q, Cmd+Tab) keep working; everything else belongs to the list.
        if event.modifierFlags.contains(.command) { return false }
        switch Int(event.keyCode) {
        case kVK_DownArrow: move(by: 1)
        case kVK_UpArrow: move(by: -1)
        case kVK_Return, kVK_ANSI_KeypadEnter: pick(row: tableView.selectedRow)
        case kVK_Escape: popover?.close()
        default: tableView.keyDown(with: event) // typing jumps to an item; Home/End/Page keys
        }
        return true
    }

    /// The table's own layout decides the height (the inset style adds padding above and below
    /// the rows), so a list that fits shows no scroll bar.
    private func fitHeightToRows() {
        guard !rows.isEmpty, let scroll = view as? NSScrollView else { return }
        tableView.reloadData()
        tableView.layoutSubtreeIfNeeded()
        let top = tableView.rect(ofRow: 0).minY
        let height = tableView.rect(ofRow: rows.count - 1).maxY + top
        let fits = height <= Self.maxHeight
        scroll.hasVerticalScroller = !fits
        scroll.verticalScrollElasticity = fits ? .none : .automatic
        preferredContentSize = NSSize(width: preferredContentSize.width, height: min(height, Self.maxHeight))
    }

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .inset
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(clicked)

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        let height = rows.reduce(CGFloat(0)) { $0 + Self.height(of: $1) }
        let widest = rows.compactMap { row -> CGFloat? in
            guard case .item(let item) = row else { return nil }
            return (item.title as NSString).size(withAttributes: [.font: Self.font]).width
        }.max() ?? 0
        // Checkmark, icon and padding around the title.
        let width = min(max(widest + 80, 240), 560)
        column.width = width
        preferredContentSize = NSSize(width: width, height: min(height, Self.maxHeight))
        view = scroll
    }

    private static func height(of row: Row) -> CGFloat {
        if case .separator = row { return separatorHeight }
        return itemHeight
    }

    private func isSelectable(_ index: Int) -> Bool {
        guard rows.indices.contains(index), case .item(let item) = rows[index] else { return false }
        return item.enabled
    }

    private func select(_ index: Int) {
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToVisible(index)
    }

    /// Next or previous item, wrapping around at either end and skipping separators.
    private func move(by step: Int) {
        guard !rows.isEmpty else { return }
        var index = tableView.selectedRow
        for _ in rows.indices {
            index = ((index + step) % rows.count + rows.count) % rows.count
            if isSelectable(index) {
                select(index)
                return
            }
        }
    }

    @objc private func clicked() {
        pick(row: tableView.clickedRow)
    }

    private func pick(row: Int) {
        guard isSelectable(row), case .item(let item) = rows[row] else { return }
        picked = true
        popover?.close()
        item.action()
    }

    func popoverDidClose(_ notification: Notification) {
        popover = nil
        KeyDispatcher.current?.endKeyboardOwnership(self)
        if !picked { onDismiss?() }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { Self.height(of: rows[row]) }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { isSelectable(row) }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        guard isSelectable(row), case .item(let item) = rows[row] else { return nil }
        return item.title
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .separator:
            let container = NSView()
            let line = NSBox()
            line.boxType = .separator
            line.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(line)
            NSLayoutConstraint.activate([
                line.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
                line.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -4),
                line.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            ])
            return container
        case .item(let item):
            return ItemCell(item: item, font: Self.font)
        }
    }

    /// Checkmark, icon, title.
    private final class ItemCell: NSTableCellView {
        init(item: Item, font: NSFont) {
            super.init(frame: .zero)
            let check = NSTextField(labelWithString: item.checked ? "✓" : "")
            check.font = font
            let icon = NSImageView(image: NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil) ?? NSImage())
            icon.contentTintColor = .secondaryLabelColor
            let title = NSTextField(labelWithString: item.title)
            title.font = font
            title.lineBreakMode = .byTruncatingMiddle
            title.textColor = item.enabled ? .labelColor : .disabledControlTextColor
            textField = title
            toolTip = item.toolTip
            for view in [check, icon, title] {
                view.translatesAutoresizingMaskIntoConstraints = false
                addSubview(view)
            }
            NSLayoutConstraint.activate([
                check.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                check.widthAnchor.constraint(equalToConstant: 14),
                check.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.leadingAnchor.constraint(equalTo: check.trailingAnchor, constant: 2),
                icon.widthAnchor.constraint(equalToConstant: 16),
                icon.heightAnchor.constraint(equalToConstant: 16),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 6),
                title.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
                title.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    }
}
