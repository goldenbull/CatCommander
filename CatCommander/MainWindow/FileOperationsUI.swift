import AppKit
import CatCore

/// Dialogs and the progress sheet for file operations, shown as sheets on the main window.
@MainActor
final class FileOperationsUI {
    private weak var window: NSWindow?

    init(window: NSWindow?) {
        self.window = window
    }

    // MARK: - Questions before an operation

    /// The copy/move target, prefilled with the other panel's folder. Nil: cancelled.
    func askTarget(kind: TransferKind, sources: [ListingEntry], suggested: String) async -> String? {
        let alert = NSAlert()
        alert.messageText = "\(kind.verb) \(Self.describe(sources)) to:"
        alert.informativeText = "A folder puts the items into it. For a single item, a new name copies it under that name."
        let field = Self.textField(suggested, width: 460)
        alert.accessoryView = field
        alert.addButton(withTitle: kind.verb)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard await present(alert) == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    func confirmDelete(_ entries: [ListingEntry], permanently: Bool) async -> Bool {
        let alert = NSAlert()
        if permanently {
            alert.messageText = "Delete \(Self.describe(entries)) immediately?"
            alert.informativeText = "This can't be undone."
            alert.alertStyle = .critical
            alert.addButton(withTitle: "Delete")
            alert.buttons[0].hasDestructiveAction = true
        } else {
            alert.messageText = "Move \(Self.describe(entries)) to the Trash?"
            alert.informativeText = Self.nameList(entries)
            alert.addButton(withTitle: "Move to Trash")
        }
        alert.addButton(withTitle: "Cancel")
        return await present(alert) == .alertFirstButtonReturn
    }

    /// Name for a new folder in `directoryName`; "a/b" makes nested folders.
    func askFolderName(in directoryName: String) async -> String? {
        let alert = NSAlert()
        alert.messageText = "New folder in “\(directoryName)”"
        alert.informativeText = "Use “/” to create nested folders."
        let field = Self.textField("New Folder", width: 320)
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard await present(alert) == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    // MARK: - Running a transfer

    /// Runs `transfer` with a progress sheet (shown once it takes a moment) and asks about
    /// conflicts and errors.
    func run(_ transfer: FileTransfer) async throws -> TransferResult {
        let sheet = ProgressSheet(title: "\(transfer.kind == .copy ? "Copying" : "Moving") \(transfer.sources.count == 1 ? "“\(transfer.sources[0].name)”" : "\(transfer.sources.count) items")…")
        let task = Task { [self] () -> TransferResult in
            let handlers = TransferHandlers(
                conflict: { conflict in await self.askConflict(conflict, sheet: sheet) },
                error: { name, error in await self.askError(name, error, kind: transfer.kind, sheet: sheet) },
                progress: { progress in
                    DispatchQueue.main.async { MainActor.assumeIsolated { sheet.update(progress) } }
                },
                password: { name, wrong in await self.askPassword(name, wrong: wrong, sheet: sheet) })
            return try await transfer.run(handlers: handlers)
        }
        sheet.onCancel = { task.cancel() }
        // Quick operations finish without a flashing sheet.
        let presenter = Task { [weak self] in
            try await Task.sleep(for: .milliseconds(300))
            self?.show(sheet)
        }
        defer {
            presenter.cancel()
            if let sheetWindow = sheet.window, sheetWindow.sheetParent != nil {
                sheetWindow.sheetParent?.endSheet(sheetWindow)
            }
        }
        return try await task.value
    }

    private func show(_ sheet: ProgressSheet) {
        guard let window, let sheetWindow = sheet.window, sheetWindow.sheetParent == nil else { return }
        window.beginSheet(sheetWindow)
    }

    private func askConflict(_ conflict: TransferConflict, sheet: ProgressSheet) async -> (ConflictResolution, applyToAll: Bool) {
        show(sheet)
        let alert = NSAlert()
        let folder = conflict.destination.deletingLastPathComponent().lastPathComponent
        alert.messageText = "“\(conflict.destination.lastPathComponent)” already exists in “\(folder)”"
        alert.informativeText = """
            Existing: \(Self.describe(size: conflict.destinationSize, modified: conflict.destinationModified, folder: conflict.destinationIsDirectory))
            New: \(Self.describe(size: conflict.source.size, modified: conflict.source.modified, folder: conflict.source.isDirectoryLike))
            """
        alert.addButton(withTitle: "Overwrite")
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Apply to all conflicts"
        let response = await present(alert, on: sheet.window)
        let all = alert.suppressionButton?.state == .on
        switch response {
        case .alertFirstButtonReturn: return (.overwrite, all)
        case .alertSecondButtonReturn: return (.skip, all)
        default: return (.cancel, false)
        }
    }

    private func askPassword(_ archiveName: String, wrong: Bool, sheet: ProgressSheet) async -> String? {
        show(sheet)
        let host = sheet.window?.sheetParent != nil ? sheet.window : window
        return await PasswordPrompt.ask(for: archiveName, wrongPassword: wrong, in: host)
    }

    private func askError(_ name: String, _ error: any Error, kind: TransferKind, sheet: ProgressSheet) async -> (ErrorResolution, applyToAll: Bool) {
        show(sheet)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn't \(kind.verb.lowercased()) “\(name)”"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "Skip")
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Cancel")
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Skip all errors"
        let response = await present(alert, on: sheet.window)
        switch response {
        case .alertFirstButtonReturn: return (.skip, alert.suppressionButton?.state == .on)
        case .alertSecondButtonReturn: return (.retry, false)
        default: return (.cancel, false)
        }
    }

    // MARK: - Helpers

    private func present(_ alert: NSAlert, on host: NSWindow? = nil) async -> NSApplication.ModalResponse {
        let target = host?.sheetParent != nil ? host : window
        if let target, target.attachedSheet == nil {
            return await alert.beginSheetModal(for: target)
        }
        return alert.runModal()
    }

    private static func textField(_ text: String, width: CGFloat) -> NSTextField {
        let field = NSTextField(string: text)
        field.frame = NSRect(x: 0, y: 0, width: width, height: 24)
        field.lineBreakMode = .byTruncatingHead
        field.cell?.isScrollable = true
        return field
    }

    static func describe(_ entries: [ListingEntry]) -> String {
        entries.count == 1 ? "“\(entries[0].item.name)”" : "\(entries.count) items"
    }

    private static func nameList(_ entries: [ListingEntry]) -> String {
        guard entries.count > 1 else { return "" }
        let names = entries.prefix(8).map(\.item.name)
        return names.joined(separator: "\n") + (entries.count > 8 ? "\n… and \(entries.count - 8) more" : "")
    }

    private static func describe(size: Int64?, modified: Date?, folder: Bool) -> String {
        let what = folder ? "folder" : size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "file"
        guard let modified else { return what }
        return "\(what), modified \(modified.formatted(date: .abbreviated, time: .shortened))"
    }
}

/// Progress for a running copy/move: current item, a bar over bytes, counts, Cancel.
@MainActor
final class ProgressSheet: NSWindowController {
    var onCancel: (() -> Void)?
    private let titleLabel = NSTextField(labelWithString: "")
    private let itemLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "Preparing…")
    private let bar = NSProgressIndicator()
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

    init(title: String) {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 140), styleMask: [.titled], backing: .buffered, defer: true)
        super.init(window: panel)
        titleLabel.stringValue = title
        titleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        titleLabel.lineBreakMode = .byTruncatingMiddle
        itemLabel.lineBreakMode = .byTruncatingMiddle
        itemLabel.textColor = .secondaryLabelColor
        countLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        bar.isIndeterminate = true
        bar.style = .bar
        bar.startAnimation(nil)
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.keyEquivalent = "\u{1b}"

        let stack = NSStackView(views: [titleLabel, itemLabel, bar, countLabel, cancelButton])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        stack.setCustomSpacing(12, after: countLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView = NSView()
        panel.contentView?.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor),
            stack.topAnchor.constraint(equalTo: panel.contentView!.topAnchor),
            stack.bottomAnchor.constraint(equalTo: panel.contentView!.bottomAnchor),
            bar.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40),
            titleLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -40),
            itemLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -40),
            cancelButton.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -20),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(_ progress: TransferProgress) {
        itemLabel.stringValue = progress.currentName
        guard progress.totalFiles > 0 else { return }
        if bar.isIndeterminate {
            bar.stopAnimation(nil)
            bar.isIndeterminate = false
            bar.minValue = 0
            bar.maxValue = 1
        }
        bar.doubleValue = progress.totalBytes > 0 ? Double(progress.doneBytes) / Double(progress.totalBytes)
            : Double(progress.doneFiles) / Double(progress.totalFiles)
        let bytes = "\(ByteCountFormatter.string(fromByteCount: progress.doneBytes, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: progress.totalBytes, countStyle: .file))"
        countLabel.stringValue = "\(progress.doneFiles) of \(progress.totalFiles) files · \(bytes)"
    }

    @objc private func cancelClicked() {
        cancelButton.isEnabled = false
        countLabel.stringValue = "Cancelling…"
        onCancel?()
    }
}
