# CatCommander

A free, open-source dual-panel file manager for macOS in the tradition of Total Commander,
written in Swift with AppKit. It is aimed at power users: keyboard first, configured with a
text file, native macOS look (system colors, dark mode).

![snapshot1](snapshots/1.png)

![snapshot2](snapshots/2.png)


## The name

We do not need a mouse, cat eats mouse, so mouse free 😁

## Requirements

- macOS 14 or later
- Xcode 27 or later

## Build and run

Open `CatCommander.xcodeproj` in Xcode and run the `CatCommander` scheme, or build from the
command line:

```bash
xcodebuild -project CatCommander.xcodeproj -scheme CatCommander -configuration Debug build
```

Core tests (no AppKit needed):

```bash
cd Packages/CatCore && swift test
```

## Packaging

```bash
./build-macos-app.sh          # build/CatCommander.app (Release, universal)
./build-macos-app.sh --dmg    # also build/CatCommander-<version>.dmg
```

The app is signed ad-hoc by default, which is enough to run it locally. To distribute it,
set `SIGN_IDENTITY` to a Developer ID Application identity; the hardened runtime is already on.

macOS ties permissions (Accessibility, Automation) to the code signature, and an ad-hoc
signature changes with every build. The script therefore resets those permissions after an
ad-hoc build (`--keep-permissions` skips that). Signing with a fixed "Apple Development"
certificate keeps them across builds.

## Features

- **Two panels with tabs.** `Tab` switches panels, `Ctrl+Tab` switches tabs. Tabs, their
  folders, hidden-file and view settings are restored at the next launch.
- **List and tree view** (`Cmd+T`), and **expand** (`Cmd+B`, `Cmd+Shift+B`): every file below a
  folder in one flat list, streamed while scanning, `Esc` cancels.
- **Marking separate from the cursor** (TC style): `Space`, `Shift+Up/Down`, `Insert`.
- **Quick filter**: typing any unbound character filters the list. Words match in any order;
  the `.*` button switches to a regular expression. In tree view, open folders that lead to a
  match stay visible.
- **Archives as folders**: zip and 7z (including encrypted ones) open with `Enter` and can be
  browsed, filtered, expanded and searched like folders. Paths look like `/path/a.zip!/dir`.
- **Packages** (`.app`, `.bundle`, …) behave like files; `Cmd+PageDown` enters them.
- **File operations**: copy `F5`, move `F6`, rename `Shift+F6`, new folder `F7`, trash `F8`,
  delete immediately `Shift+F8`, view `F3`, edit `F4`.
- **Find** (`Opt+F7`): by name (substring or glob) or regular expression, live results; `Enter`
  opens the result's folder in a new tab with the cursor on it.
- **Navigation**: path bar with history (`Cmd+L` / `Opt+D` to edit, `Opt+H` for recent folders, one list shared by all panels and tabs and kept between launches),
  a column browser for picking folders, a quick-access bar for common folders and volumes
  (Network opens `/Volumes`), and a favorites menu (`Cmd+D`) saved in `favorites.json`.
- **Elsewhere**: open a terminal in the current folder (`Cmd+G`), Finder's Get Info window
  (`Cmd+I`).

The full list of commands and their current keys is in **CatCommander ▸ Keyboard Shortcuts**.

## Configuration

Settings live in `~/.config/catcommander/config.yaml` (or `$XDG_CONFIG_HOME/catcommander/`).
**CatCommander ▸ Open Config Folder** opens the folder; changes apply as soon as the file is
saved. `config.example.yaml` next to it lists every command with its default keys and is
regenerated at each launch.

```yaml
shortcuts:
  copy: F5                     # one key
  rename: [Shift+F6, F2]       # several keys; the first one is shown in menus
  openTerminal: []             # empty list = unbound
  systemInterception: true     # level-2 key interception, see below
quickAccess:                   # replaces the default quick-access folders
  - { name: Projects, path: ~/src }
terminal: iTerm                # app for "Open Terminal Here"; default Terminal
```

A command listed under `shortcuts:` replaces all of its default keys; unlisted commands keep
theirs. Command names are camelCase. Unknown commands or keys are skipped with a notice; if two
commands claim one key, the later one wins. A file that does not parse keeps the previous
configuration.

## Design

### Structure

- `Packages/CatCore`: a local Swift package with no AppKit dependency — file system providers,
  listings, search, filters, keymap and configuration. Tested with Swift Testing.
- `CatArchiveZip` (ZIPFoundation) and `CatArchive7z` (PLzmaSDK): built-in archive plugins.
- `CatCommander/`: the AppKit app — windows, panels, file list, menus and key handling.

Third-party dependencies are kept to Yams, ZIPFoundation and PLzmaSDK. Logging uses
`os.Logger` (subsystem `com.catcommander.app`).

### One path for keys

Every bound key goes through one dispatcher, never through menu key equivalents or controls
doing their own handling:

1. `CatApplication.sendEvent` sees each key-down before AppKit does, turns it into a chord and
   looks it up in the keymap.
2. While a text field is editing, text-editing keys (arrows, `Enter`, `Esc`, `Cmd+C/V/X/A/Z`, …)
   go to the field instead.
3. The command goes down a chain of handlers: app → window → active panel → active tab.

Menus and toolbar buttons are other entry points to the same commands. Menu items show the
first key from the current keymap and are rebuilt when the config reloads. Keys typed in
dialogs and sheets stay in those windows.

Keys the system takes before the app sees them (Mission Control's `Ctrl+arrows`, media keys on
`F3`/`F4`) are caught by a second level: a session event tap, active only while CatCommander is
in front, that swallows bound keys only. It needs the Accessibility permission (on macOS 27.3 and
later, for all applications, not only chosen ones); without it the app keeps working with level 1
and shows a warning bar at the top of the window. `Cmd+Tab` and `Cmd+Space`
cannot be taken reliably and are not bound.

### Panels and tabs

Each panel has one file list view; a tab is only data (location, back/forward history, view mode, sort,
cursor, marks, scroll position, expanded tree nodes). Switching tabs reloads the shared view,
which keeps keyboard focus simple. The same outline view serves list and tree mode.

### Providers and plugins

A resource is identified by a provider plus a path inside it. Local folders, archives and
expanded listings are all providers or listing sources, so the panels need not know which
one they show.

An archive plugin only lists an archive's flat entries and reads single entries. A shared
provider builds the folder tree from them (normalizing paths, rejecting `..`, adding missing
folders), so browsing, tree view, expand and find work for every format. Plugins are
registered at compile time (`registry.register(ZipPlugin())`); there is no runtime loading,
which keeps the hardened runtime's library validation on. The same protocol can serve other
"file as folder" formats later.

Archive passwords are asked for when needed and kept in memory for the session only.
