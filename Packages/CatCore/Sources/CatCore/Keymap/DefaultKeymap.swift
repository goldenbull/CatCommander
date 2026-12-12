/// Built-in bindings: Total Commander conventions with Cmd where TC uses Ctrl, ported from the
/// Avalonia version's macOS table. `Ctrl+Tab` deliberately stays Ctrl - `Cmd+Tab` is the system
/// app switcher and cannot be taken reliably.
public enum DefaultKeymap {
    public static let bindings: [Command: [String]] = [
        .goIntoCurrentFolder: ["Enter"],
        .stepIntoFolder: ["Right"],
        .stepOutOfFolder: ["Left"],
        .goBackInHistory: ["Opt+Left"],
        .goForwardInHistory: ["Opt+Right"],
        .gotoFirstItem: ["Home"],
        .gotoLastItem: ["End"],
        .pageUp: ["PageUp"],
        .pageDown: ["PageDown"],
        .enterItem: ["Cmd+PageDown"],
        .openWithDefaultApp: ["Shift+Enter"],
        .focusPathBar: ["Cmd+L"],
        .showFavorites: ["Cmd+D"],
        .showHistory: ["Opt+H"],
        .goHome: ["Cmd+Shift+H"],
        .refresh: ["Cmd+R"],

        .toggleMark: ["Space"],
        .selectAndMoveUp: ["Shift+Up"],
        .selectAndMoveDown: ["Shift+Down", "Insert"],
        .selectAll: ["Cmd+A"],
        .clearSelection: ["Escape"],
        .reverseSelection: ["Cmd+Shift+R"],

        .toggleViewMode: ["Cmd+T"],
        .toggleHiddenFiles: ["Cmd+.", "Cmd+Shift+."],
        .expandCurrentFolder: ["Cmd+B"],
        .expandSelectedFolders: ["Cmd+Shift+B"],
        .sortByName: ["Cmd+F3"],
        .sortByExtension: ["Cmd+F4"],
        .sortBySize: ["Cmd+F6"],
        .sortByDate: ["Cmd+F5"],

        .newTab: ["Cmd+N"],
        .openSelectedFolderInNewTab: ["Cmd+Up"],
        .closeTab: ["Cmd+W"],
        .switchTabInSamePanel: ["Ctrl+Tab"],
        .switchTabInSamePanelBackwards: ["Ctrl+Shift+Tab"],
        .switchPanel: ["Tab"],
        .openCurrentFolderInLeftPanel: ["Cmd+Left"],
        .openCurrentFolderInRightPanel: ["Cmd+Right"],

        .copyContainerPath: ["Cmd+1"],
        .copyItemNames: ["Cmd+2"],
        .copyItemPaths: ["Cmd+3"],

        .copy: ["F5"],
        .move: ["F6"],
        .rename: ["F2"],
        .delete: ["Delete", "Backspace"],
        .deletePermanently: ["Shift+Delete", "Shift+Backspace"],
        .createDirectory: ["F7"],
        .previewFile: ["F3"],
        .editFile: ["F4"],
        .openFind: ["Opt+F7", "Cmd+F"],
        .openBatchRename: ["Cmd+M"],
        .openTerminal: ["Cmd+G"],
        .showInfo: ["Cmd+I"],
        .copyFilesToClipboard: ["Cmd+C"],
        .cutFilesToClipboard: ["Cmd+X"],
        .pasteFiles: ["Cmd+V"],
        .pasteFilesAsMove: ["Cmd+Opt+V"],
        // TC: Alt+F5 packs, Alt+F9 unpacks.
        .compress: ["Opt+F5"],
        .extractArchive: ["Opt+F9"],
    ]

    /// Parsed defaults; a malformed entry here is a programming error.
    public static var chords: [Command: [KeyChord]] {
        bindings.mapValues { $0.map { try! KeyChord.parse($0) } }
    }
}
