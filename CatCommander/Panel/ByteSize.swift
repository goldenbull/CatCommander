import Foundation

/// Sizes as the panels show them: "0 KB", never "Zero KB".
enum ByteSize {
    static func string(_ bytes: Int64) -> String {
        formatter.string(fromByteCount: bytes)
    }

    nonisolated(unsafe) private static let formatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()
}
