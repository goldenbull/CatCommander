import AppKit
import CatCore

/// [folder browser ▾] [ editable address ] [history ▾]
@MainActor
final class PathBarView: NSView, NSTextFieldDelegate {
    let field = NSTextField()
    private let browseButton = NSButton()
    private let historyButton = NSButton()

    /// User pressed Enter in the address field.
    var onSubmit: ((String) -> Void)?
    /// User pressed Escape in the address field.
    var onCancel: (() -> Void)?
    var onBrowse: ((NSView) -> Void)?
    var onHistory: ((NSView) -> Void)?

    var isActive = false { didSet { needsDisplay = true } }
    private var displayedAddress = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        configure(browseButton, symbol: "folder", tooltip: "Browse Folders", action: #selector(browse))
        configure(historyButton, symbol: "clock.arrow.circlepath", tooltip: "Recent Folders", action: #selector(showHistory))

        field.delegate = self
        field.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        field.lineBreakMode = .byTruncatingHead
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.bezelStyle = .roundedBezel
        field.controlSize = .small
        field.target = self
        field.action = #selector(submit)
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)

        NSLayoutConstraint.activate([
            browseButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            browseButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            field.leadingAnchor.constraint(equalTo: browseButton.trailingAnchor, constant: 4),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            historyButton.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 4),
            historyButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            historyButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func configure(_ button: NSButton, symbol: String, tooltip: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        button.bezelStyle = .accessoryBarAction
        button.isBordered = false
        button.refusesFirstResponder = true
        button.toolTip = tooltip
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
    }

    func show(address: String) {
        displayedAddress = address
        // Don't clobber what the user is typing.
        if field.currentEditor() == nil { field.stringValue = address }
    }

    func beginEditing() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    /// The active panel's path bar is tinted, like TC's highlighted panel header.
    override func draw(_ dirtyRect: NSRect) {
        if isActive {
            NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
            bounds.fill()
        }
    }

    @objc private func submit() { onSubmit?(field.stringValue) }
    @objc private func browse() { onBrowse?(browseButton) }
    @objc private func showHistory() { onHistory?(historyButton) }

    /// The Recent Folders list under its button, as if it were clicked (Opt+H).
    func openHistory() { showHistory() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            field.stringValue = displayedAddress
            onCancel?()
            return true
        }
        return false
    }
}

/// Finder-style column browser in a popover for picking a local folder.
@MainActor
final class FolderBrowserController: NSViewController, NSBrowserDelegate {
    private final class Node {
        let path: String
        let name: String
        private var cachedChildren: [Node]?
        private let showHidden: Bool

        init(path: String, name: String, showHidden: Bool) {
            self.path = path
            self.name = name
            self.showHidden = showHidden
        }

        var children: [Node] {
            if let cachedChildren { return cachedChildren }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
            let folders = names.compactMap { name -> Node? in
                guard showHidden || !name.hasPrefix(".") else { return nil }
                let full = VirtualPath.join(path, name)
                guard let item = try? LocalFileSystemProvider.shared.item(at: full), item.isDirectoryLike,
                      showHidden || !item.isHidden else { return nil }
                return Node(path: full, name: name, showHidden: showHidden)
            }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            cachedChildren = folders
            return folders
        }
    }

    private let root: Node
    private let startPath: String
    private let browser = ChooserBrowser()
    var onChoose: ((String) -> Void)?

    init(startPath: String, showHidden: Bool) {
        self.root = Node(path: "/", name: "/", showHidden: showHidden)
        self.startPath = startPath
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        browser.frame = NSRect(x: 0, y: 0, width: 720, height: 360)
        browser.delegate = self
        browser.maxVisibleColumns = 4
        browser.minColumnWidth = 160
        browser.hasHorizontalScroller = true
        browser.allowsEmptySelection = false
        browser.target = self
        browser.doubleAction = #selector(choose)
        browser.onEnter = { [weak self] in self?.choose() }
        view = browser
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        browser.loadColumnZero()
        selectStartPath()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(browser)
    }

    private func selectStartPath() {
        var indexes: [Int] = []
        var node = root
        for component in VirtualPath.components(startPath) {
            guard let index = node.children.firstIndex(where: { $0.name == component }) else { break }
            indexes.append(index)
            node = node.children[index]
        }
        guard !indexes.isEmpty else { return }
        browser.selectionIndexPath = IndexPath(indexes: indexes)
    }

    @objc private func choose() {
        guard let node = browser.item(at: browser.selectionIndexPath ?? IndexPath()) as? Node else { return }
        onChoose?(node.path)
    }

    func rootItem(for browser: NSBrowser) -> Any? { root }

    func browser(_ browser: NSBrowser, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Node ?? root).children.count
    }

    func browser(_ browser: NSBrowser, child index: Int, ofItem item: Any?) -> Any {
        (item as? Node ?? root).children[index]
    }

    func browser(_ browser: NSBrowser, isLeafItem item: Any?) -> Bool { false }

    func browser(_ browser: NSBrowser, objectValueForItem item: Any?) -> Any? {
        (item as? Node)?.name
    }
}

/// NSBrowser that reports Enter (choose the selected folder).
final class ChooserBrowser: NSBrowser {
    var onEnter: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 76 {
            onEnter?()
        } else {
            super.keyDown(with: event)
        }
    }
}
