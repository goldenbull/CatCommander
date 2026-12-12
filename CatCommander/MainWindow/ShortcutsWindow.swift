import AppKit
import CatCore

/// CatCommander > Keyboard Shortcuts: every command, its effective keys and whether they come from the
/// defaults or config.yaml. An app-modal dialog: the main window waits until Esc, Cmd+W or the
/// close button ends it. Refreshed when the config reloads while it is open.
@MainActor
final class ShortcutsWindowController: NSWindowController, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private struct Row {
        let command: Command
        let operation: String
        let shortcuts: String
        let source: String
    }

    private enum Column: String, CaseIterable {
        case operation, shortcuts, source

        var title: String {
            switch self {
            case .operation: "Operation"
            case .shortcuts: "Shortcuts"
            case .source: "Source"
            }
        }

        var width: CGFloat {
            switch self {
            case .operation: 230
            case .shortcuts: 250
            case .source: 90
            }
        }
    }

    private let tableView = NSTableView()
    private let footer = NSTextField(labelWithString: "")
    private var rows: [Row] = []

    init() {
        let window = ShortcutsWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 560),
                                     styleMask: [.titled, .closable, .resizable],
                                     backing: .buffered, defer: true)
        window.title = Command.showShortcuts.title
        window.minSize = NSSize(width: 420, height: 240)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.setFrameAutosaveName("ShortcutsWindow")
        window.delegate = self
        buildContent(in: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Returns when the dialog is closed.
    func runModal(keymap: Keymap, configFile: URL, over parent: NSWindow?) {
        update(keymap: keymap, configFile: configFile)
        guard let window, !window.isVisible else { return }
        // Centered on the main window; the saved size is kept.
        if let parent {
            var frame = window.frame
            frame.origin.x = parent.frame.midX - frame.width / 2
            frame.origin.y = parent.frame.midY - frame.height / 2
            window.setFrame(frame, display: false)
        } else {
            window.center()
        }
        window.makeFirstResponder(tableView)
        tableView.scrollRowToVisible(0)
        NSApp.runModal(for: window)
    }

    func windowWillClose(_ notification: Notification) {
        if NSApp.modalWindow === window { NSApp.stopModal() }
    }

    /// New bindings after a config reload; keeps the current sort.
    func update(keymap: Keymap, configFile: URL) {
        rows = Command.allCases.map { command in
            Row(command: command,
                operation: command.title.replacingOccurrences(of: "…", with: ""),
                shortcuts: keymap.chords(for: command).map(\.description).joined(separator: ", "),
                source: keymap.source(for: command) == .configFile ? "Config file" : "Default")
        }
        sortRows()
        tableView.reloadData()
        let overridden = keymap.overriddenCommands.count
        footer.stringValue = "\(rows.count) commands, \(overridden) set in "
            + configFile.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func buildContent(in window: NSWindow) {
        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.rawValue))
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.minWidth = 60
            tableColumn.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true)
            tableView.addTableColumn(tableColumn)
        }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.style = .fullWidth
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.allowsColumnReordering = false

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        footer.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        footer.textColor = .secondaryLabelColor
        footer.lineBreakMode = .byTruncatingMiddle

        let content = NSView()
        for view in [scroll, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            footer.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -7),
        ])
        window.contentView = content
    }

    /// Unsorted (no header clicked) = menu order of the command list.
    private func sortRows() {
        guard let descriptor = tableView.sortDescriptors.first, let key = descriptor.key,
              let column = Column(rawValue: key) else {
            rows.sort { $0.command.order < $1.command.order }
            return
        }
        func value(_ row: Row) -> String {
            switch column {
            case .operation: row.operation
            case .shortcuts: row.shortcuts
            case .source: row.source
            }
        }
        rows.sort { lhs, rhs in
            let left = value(lhs), right = value(rhs)
            // Unbound commands go last either way.
            if left.isEmpty != right.isEmpty { return right.isEmpty }
            let order = left.localizedStandardCompare(right)
            if order == .orderedSame { return lhs.command.order < rhs.command.order }
            return descriptor.ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    // MARK: - Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let identifier = tableColumn?.identifier, let column = Column(rawValue: identifier.rawValue) else { return nil }
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView ?? makeCell(identifier)
        let item = rows[row]
        let field = cell.textField
        switch column {
        case .operation:
            field?.stringValue = item.operation
            field?.textColor = .labelColor
        case .shortcuts:
            field?.stringValue = item.shortcuts.isEmpty ? "—" : item.shortcuts
            field?.textColor = item.shortcuts.isEmpty ? .tertiaryLabelColor : .labelColor
        case .source:
            field?.stringValue = item.source
            field?.textColor = item.source == "Default" ? .secondaryLabelColor : .controlAccentColor
        }
        field?.toolTip = column == .operation ? item.command.rawValue : nil
        return cell
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        sortRows()
        tableView.reloadData()
    }

    private func makeCell(_ identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}

/// Closes on Esc and Cmd+W: both are bound to main-window commands, so no menu item does it here.
private final class ShortcutsWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { performClose(sender) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

private extension Command {
    /// Position in `allCases`: commands are declared grouped by area.
    var order: Int { Command.allCases.firstIndex(of: self) ?? 0 }
}
