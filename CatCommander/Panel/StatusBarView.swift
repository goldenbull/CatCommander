import AppKit
import CatCore

/// One line under the file list: marked/total counts and sizes, free space, scan progress.
@MainActor
final class StatusBarView: NSView {
    private let left = NSTextField(labelWithString: "")
    private let right = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        for label in [left, right] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        right.alignment = .right
        right.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.leadingAnchor.constraint(greaterThanOrEqualTo: left.trailingAnchor, constant: 8),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 20),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func update(tab: TabModel) {
        let visible = tab.showHidden ? tab.entries : tab.entries.filter { !$0.item.isHidden }
        let files = visible.filter { !$0.item.isDirectoryLike }
        let folders = visible.count - files.count
        let markedEntries = visible.filter { tab.marks.contains($0.resource) }
        let markedFiles = markedEntries.filter { !$0.item.isDirectoryLike }
        let totalSize = files.reduce(Int64(0)) { $0 + ($1.item.size ?? 0) }
        let markedSize = markedFiles.reduce(Int64(0)) { $0 + ($1.item.size ?? 0) }

        var text = "\(Self.size(markedSize)) / \(Self.size(totalSize)) in \(markedFiles.count) / \(files.count) files, "
            + "\(markedEntries.count - markedFiles.count) / \(folders) folders"
        if tab.isExpanded {
            text = (tab.isLoading ? "Scanning… " : "") + "\(visible.count) items · " + text
        }
        left.stringValue = text
        right.stringValue = Self.freeSpace(for: tab.location) ?? ""
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func freeSpace(for location: ResourceRef?) -> String? {
        guard let url = location?.localURL,
              let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let free = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return "\(size(free)) free"
    }
}
