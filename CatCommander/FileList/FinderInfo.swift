import AppKit

/// Cmd+I: Finder's own Get Info window for files and folders, as in Finder. There is no public
/// API for that window, so this asks Finder through Apple Events; the first use shows macOS's
/// "CatCommander wants to control Finder" prompt.
@MainActor
enum FinderInfo {
    /// Finder opens one window per item; past this many, the rest are left out.
    static let maxWindows = 20

    /// Returns a message for the user when Finder could not show the windows.
    static func show(_ urls: [URL]) -> String? {
        guard !urls.isEmpty else { return nil }
        let shown = urls.prefix(maxWindows)
        // Coercing to alias outside the Finder block: inside it, "POSIX file" isn't reliable.
        let items = shown.enumerated().map { index, url in
            "set item\(index) to (POSIX file \"\(escape(url.path(percentEncoded: false)))\") as alias"
        }
        let opens = shown.indices.map { "open information window of item\($0)" }
        let source = (items + ["tell application \"Finder\"", "activate"] + opens + ["end tell"]).joined(separator: "\n")

        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            switch error[NSAppleScript.errorNumber] as? Int {
            case -1743:
                return "CatCommander may not control Finder. Allow it in System Settings > Privacy & Security > Automation."
            case -128:
                return nil
            default:
                let text = error[NSAppleScript.errorMessage] as? String ?? "unknown error"
                return "Finder could not show info: \(text)"
            }
        }
        if urls.count > shown.count {
            return "Showing info for the first \(shown.count) of \(urls.count) items"
        }
        return nil
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}
