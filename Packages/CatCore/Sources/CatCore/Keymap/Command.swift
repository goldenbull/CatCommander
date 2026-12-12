/// Every action that can be bound to a key, chosen from a menu or clicked on the toolbar.
/// The raw value is the key used in `config.yaml` (camelCase), so renaming a case is a
/// breaking change for users' configs.
public enum Command: String, CaseIterable, Sendable, Codable {
    // Navigation
    case goIntoCurrentFolder
    case goBackToParentFolder
    /// Right: in tree mode opens the row's folder node (or moves to its first child); elsewhere
    /// enters folders and archives but, unlike Open, never opens files.
    case stepIntoFolder
    /// Left: in tree mode closes the open node (or moves to its parent row); elsewhere, and at
    /// the top level, the enclosing folder.
    case stepOutOfFolder
    case goBackInHistory
    case goForwardInHistory
    case gotoFirstItem
    case gotoLastItem
    case pageUp
    case pageDown
    case enterItem
    case openWithDefaultApp
    case revealInFinder
    case showInfo
    case focusPathBar
    case showFavorites
    case showHistory
    case goHome
    case refresh

    // Marking (TC-style multi-selection, separate from the cursor)
    case toggleMark
    case selectAndMoveUp
    case selectAndMoveDown
    case selectAll
    case clearSelection
    case reverseSelection

    // View
    case toggleViewMode
    case toggleHiddenFiles
    case expandCurrentFolder
    case expandSelectedFolders
    case sortByName
    case sortByExtension
    case sortBySize
    case sortByDate

    // Tabs and panels
    case newTab
    case openSelectedFolderInNewTab
    case closeTab
    case switchTabInSamePanel
    case switchTabInSamePanelBackwards
    case switchPanel
    case openCurrentFolderInLeftPanel
    case openCurrentFolderInRightPanel

    // Clipboard text
    case copyContainerPath
    case copyItemNames
    case copyItemPaths

    // File operations (not implemented yet - shown disabled)
    case copy
    case move
    case rename
    case delete
    case deletePermanently
    case createDirectory
    case previewFile
    case editFile
    case openFind
    case openBatchRename
    case openTerminal
    case copyFilesToClipboard
    case cutFilesToClipboard
    case pasteFiles
    case pasteFilesAsMove
    case compress
    case extractArchive

    // App
    case openConfigFolder
    case reloadConfig
    case showShortcuts

    /// Menu and tooltip title.
    public var title: String {
        switch self {
        case .goIntoCurrentFolder: "Open"
        case .goBackToParentFolder: "Enclosing Folder"
        case .stepIntoFolder: "Expand or Enter Folder"
        case .stepOutOfFolder: "Collapse or Enclosing Folder"
        case .goBackInHistory: "Back"
        case .goForwardInHistory: "Forward"
        case .gotoFirstItem: "First Item"
        case .gotoLastItem: "Last Item"
        case .pageUp: "Page Up"
        case .pageDown: "Page Down"
        case .enterItem: "Show Package Contents"
        case .openWithDefaultApp: "Open with Default App"
        case .revealInFinder: "Reveal in Finder"
        case .showInfo: "Get Info"
        case .focusPathBar: "Go to Path…"
        case .showFavorites: "Favorites…"
        case .showHistory: "Recent Folders…"
        case .goHome: "Home"
        case .refresh: "Refresh"
        case .toggleMark: "Mark / Unmark"
        case .selectAndMoveUp: "Mark and Move Up"
        case .selectAndMoveDown: "Mark and Move Down"
        case .selectAll: "Mark All"
        case .clearSelection: "Unmark All"
        case .reverseSelection: "Invert Marks"
        case .toggleViewMode: "Toggle List / Tree"
        case .toggleHiddenFiles: "Show Hidden Files"
        case .expandCurrentFolder: "Expand Current Folder"
        case .expandSelectedFolders: "Expand Marked Folders"
        case .sortByName: "Sort by Name"
        case .sortByExtension: "Sort by Extension"
        case .sortBySize: "Sort by Size"
        case .sortByDate: "Sort by Date"
        case .newTab: "New Tab"
        case .openSelectedFolderInNewTab: "Open Folder in New Tab"
        case .closeTab: "Close Tab"
        case .switchTabInSamePanel: "Next Tab"
        case .switchTabInSamePanelBackwards: "Previous Tab"
        case .switchPanel: "Switch Panel"
        case .openCurrentFolderInLeftPanel: "Open Folder in Left Panel"
        case .openCurrentFolderInRightPanel: "Open Folder in Right Panel"
        case .copyContainerPath: "Copy Folder Path"
        case .copyItemNames: "Copy Names"
        case .copyItemPaths: "Copy Paths"
        case .copy: "Copy…"
        case .move: "Move…"
        case .rename: "Rename"
        case .delete: "Move to Trash…"
        case .deletePermanently: "Delete Immediately…"
        case .createDirectory: "New Folder…"
        case .previewFile: "Open in Preview"
        case .editFile: "Edit"
        case .openFind: "Find…"
        case .openBatchRename: "Batch Rename…"
        case .openTerminal: "Open Terminal Here"
        case .copyFilesToClipboard: "Copy Files"
        case .cutFilesToClipboard: "Cut Files"
        case .pasteFiles: "Paste Files"
        case .pasteFilesAsMove: "Move Files Here"
        case .compress: "Compress…"
        case .extractArchive: "Extract…"
        case .openConfigFolder: "Open Config Folder"
        case .reloadConfig: "Reload Config"
        case .showShortcuts: "Keyboard Shortcuts"
        }
    }
}
