import AppKit
import CatCore

/// The Find dialog (Opt+F7): searches the active folder and everything below it by name.
///
/// Results update while typing. Up/Down pick a result without leaving the pattern field, Enter
/// (or a double-click) closes the dialog and shows the result in a new tab, Esc closes it and does
/// nothing. The pattern and mode are kept for the next search.
@MainActor
final class FindSheet: NSWindowController, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// Stops a search that matches too much to be useful.
    private static let maxResults = 10_000

    private let patternField = NSTextField()
    private let modeButton = NSButton(title: ".*", target: nil, action: nil)
    private let locationLabel = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let goButton = NSButton(title: "Go to File", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

    private var root: ResourceRef?
    private var onChoose: ((ListingEntry) -> Void)?
    private var results: [ListingEntry] = []
    private var searchTask: Task<Void, Never>?
    private var mode: NamePattern.Mode = .name

    init() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 680, height: 460),
                            styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        panel.minSize = NSSize(width: 460, height: 300)
        super.init(window: panel)
        buildLayout(in: panel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: - Showing

    /// Shows the dialog as a sheet on `parent`, searching under `root`.
    func begin(in root: ResourceRef, on parent: NSWindow, choose: @escaping (ListingEntry) -> Void) {
        guard let sheet = window, sheet.sheetParent == nil else { return }
        self.root = root
        onChoose = choose
        locationLabel.stringValue = root.externalAddress
        locationLabel.toolTip = root.externalAddress
        results = []
        table.reloadData()
        parent.beginSheet(sheet)
        sheet.makeFirstResponder(patternField)
        patternField.currentEditor()?.selectAll(nil)
        search()
    }

    private func dismiss() {
        searchTask?.cancel()
        searchTask = nil
        onChoose = nil
        if let sheet = window, let parent = sheet.sheetParent {
            parent.endSheet(sheet)
        }
    }

    @objc private func accept(_ sender: Any?) {
        let row = table.selectedRow >= 0 ? table.selectedRow : (results.isEmpty ? -1 : 0)
        guard row >= 0, row < results.count else {
            NSSound.beep()
            return
        }
        let choose = onChoose
        let entry = results[row]
        dismiss()
        choose?(entry)
    }

    @objc private func cancel(_ sender: Any?) {
        dismiss()
    }

    @objc private func toggleMode(_ sender: NSButton) {
        mode = sender.state == .on ? .regex : .name
        updateModeLook()
        search()
    }

    // MARK: - Searching

    private func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.search()
        }
    }

    private func search() {
        searchTask?.cancel()
        searchTask = nil
        results = []
        table.reloadData()
        patternField.textColor = .labelColor
        guard let root else { return }
        let pattern: NamePattern
        do {
            guard let parsed = try NamePattern(patternField.stringValue, mode: mode) else {
                statusLabel.stringValue = mode == .regex ? "Type a regular expression" : "Type part of a name, or a pattern like *.jpg"
                return
            }
            pattern = parsed
        } catch {
            patternField.textColor = .systemRed
            statusLabel.stringValue = error.localizedDescription
            return
        }
        statusLabel.stringValue = "Searching…"
        searchTask = Task { [weak self] in
            var stopped = false
            var failure: Error?
            do {
                for try await batch in FileSearch.run(in: root, matching: pattern) {
                    guard let self, !Task.isCancelled else { return }
                    let room = Self.maxResults - results.count
                    append(Array(batch.prefix(room)))
                    if batch.count >= room {
                        stopped = true
                        break
                    }
                    statusLabel.stringValue = "Searching… \(Self.count(results.count))"
                }
            } catch {
                failure = error
            }
            guard let self, !Task.isCancelled else { return }
            if let failure, !(failure is CancellationError) {
                statusLabel.stringValue = "Cannot search: \(failure.localizedDescription)"
            } else if stopped {
                statusLabel.stringValue = "Stopped at \(Self.count(results.count)); narrow the pattern to see the rest"
            } else {
                statusLabel.stringValue = results.isEmpty ? "No matches" : Self.count(results.count)
            }
            searchTask = nil
        }
    }

    private func append(_ batch: [ListingEntry]) {
        guard !batch.isEmpty else { return }
        let start = results.count
        results += batch
        table.insertRows(at: IndexSet(start..<results.count), withAnimation: [])
        if table.selectedRow < 0 {
            table.selectRowIndexes([0], byExtendingSelection: false)
        }
    }

    private static func count(_ n: Int) -> String {
        n == 1 ? "1 match" : "\(n.formatted()) matches"
    }

    // MARK: - Pattern field

    func controlTextDidChange(_ notification: Notification) {
        // Wait for an input method (pinyin, …) to commit its text.
        if let editor = patternField.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        patternField.textColor = .labelColor
        scheduleSearch()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): moveSelection(by: -1)
        case #selector(NSResponder.moveDown(_:)): moveSelection(by: 1)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): moveSelection(by: -pageRows)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): moveSelection(by: pageRows)
        case #selector(NSResponder.insertNewline(_:)): accept(nil)
        case #selector(NSResponder.cancelOperation(_:)): cancel(nil)
        default: return false
        }
        return true
    }

    private var pageRows: Int {
        let height = table.enclosingScrollView?.contentView.bounds.height ?? 0
        return max(1, Int(height / max(table.rowHeight + table.intercellSpacing.height, 1)) - 1)
    }

    private func moveSelection(by delta: Int) {
        guard !results.isEmpty else { return }
        let row = min(max(table.selectedRow + delta, 0), results.count - 1)
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    // MARK: - Results table

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn, row < results.count else { return nil }
        let entry = results[row]
        let cell = tableView.makeView(withIdentifier: column.identifier, owner: nil) as? NSTableCellView ?? makeCell(column.identifier)
        if column.identifier == Self.nameColumn {
            cell.textField?.stringValue = entry.item.name
            cell.imageView?.image = IconCache.shared.icon(for: entry) { [weak self] in
                guard let self, row < results.count, results[row] == entry else { return }
                table.reloadData(forRowIndexes: [row], columnIndexes: [0])
            }
        } else {
            cell.textField?.stringValue = entry.relativeDirectory.isEmpty ? "." : entry.relativeDirectory
        }
        cell.toolTip = entry.resource.externalAddress
        return cell
    }

    private static let nameColumn = NSUserInterfaceItemIdentifier("name")
    private static let folderColumn = NSUserInterfaceItemIdentifier("folder")

    private func makeCell(_ identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = identifier
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = identifier == Self.nameColumn ? .byTruncatingTail : .byTruncatingHead
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(text)
        cell.textField = text
        var constraints = [
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ]
        if identifier == Self.nameColumn {
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(image)
            cell.imageView = image
            constraints += [
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 4),
            ]
        } else {
            text.textColor = .secondaryLabelColor
            constraints.append(text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2))
        }
        NSLayoutConstraint.activate(constraints)
        return cell
    }

    // MARK: - Layout

    private func buildLayout(in panel: NSPanel) {
        let findLabel = NSTextField(labelWithString: "Find:")
        let inLabel = NSTextField(labelWithString: "In:")
        for label in [findLabel, inLabel] {
            label.alignment = .right
            label.widthAnchor.constraint(equalToConstant: 34).isActive = true
        }

        modeButton.bezelStyle = .accessoryBarAction
        modeButton.setButtonType(.pushOnPushOff)
        modeButton.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        modeButton.refusesFirstResponder = true
        modeButton.target = self
        modeButton.action = #selector(toggleMode(_:))
        updateModeLook()

        patternField.delegate = self
        patternField.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        patternField.lineBreakMode = .byClipping
        patternField.cell?.isScrollable = true

        locationLabel.lineBreakMode = .byTruncatingMiddle
        locationLabel.textColor = .secondaryLabelColor
        locationLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let findRow = NSStackView(views: [findLabel, modeButton, patternField])
        let inRow = NSStackView(views: [inLabel, locationLabel])
        for row in [findRow, inRow] {
            row.orientation = .horizontal
            row.spacing = 6
        }

        let name = NSTableColumn(identifier: Self.nameColumn)
        name.title = "Name"
        name.width = 300
        let folder = NSTableColumn(identifier: Self.folderColumn)
        folder.title = "Folder"
        folder.width = 300
        table.addTableColumn(name)
        table.addTableColumn(folder)
        table.dataSource = self
        table.delegate = self
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.target = self
        table.doubleAction = #selector(accept(_:))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        cancelButton.keyEquivalent = "\u{1b}"
        goButton.target = self
        goButton.action = #selector(accept(_:))
        goButton.keyEquivalent = "\r"
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [statusLabel, spacer, cancelButton, goButton])
        buttons.orientation = .horizontal

        let stack = NSStackView(views: [findRow, inRow, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        panel.contentView = content
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            findRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            inRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
        ])
    }

    private func updateModeLook() {
        modeButton.state = mode == .regex ? .on : .off
        modeButton.toolTip = mode == .regex
            ? "Regular expression, searched in the name. Click for name patterns."
            : "Name pattern: part of a name, or wildcards * ? [ ] for the whole name. Click for a regular expression."
        patternField.placeholderString = mode == .regex ? #"Regular expression, e.g. ^\d{8}\.cf"# : "Part of a name, or *.jpg"
    }
}
