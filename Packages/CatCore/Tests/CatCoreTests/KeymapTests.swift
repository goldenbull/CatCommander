import Testing
@testable import CatCore

struct KeyChordTests {
    @Test(arguments: [
        ("Cmd+Shift+B", "Shift+Cmd+B"),
        ("f5", "F5"),
        ("ctrl+tab", "Ctrl+Tab"),
        ("Alt+F7", "Opt+F7"),
        ("Command+.", "Cmd+."),
        ("Cmd++", "Cmd++"),
        ("Return", "Enter"),
        ("Opt+Esc", "Opt+Escape"),
        ("PgDn", "PageDown"),
    ])
    func parsesAndFormatsCanonically(input: String, canonical: String) throws {
        #expect(try KeyChord.parse(input).description == canonical)
    }

    @Test func parsingIsCaseInsensitiveForLetters() throws {
        #expect(try KeyChord.parse("Cmd+b") == KeyChord.parse("CMD+B"))
    }

    @Test(arguments: ["", "Cmd+", "Hyper+X", "Cmd+Banana"])
    func rejectsMalformed(input: String) {
        #expect(throws: KeyChord.ParseError.self) { try KeyChord.parse(input) }
    }

    @Test func textEditingReservations() throws {
        let reserved = ["Left", "Shift+Right", "Opt+Left", "Cmd+Left", "Enter", "Escape", "Space", "a",
                        "Shift+A", "Cmd+C", "Cmd+V", "Cmd+A", "Backspace", "Ctrl+A", "Tab"]
        let free = ["F5", "Cmd+B", "Ctrl+Tab", "Cmd+R", "Opt+F7", "Cmd+Shift+B", "Cmd+1"]
        for text in reserved { #expect(try KeyChord.parse(text).isReservedForTextEditing, "\(text)") }
        for text in free { #expect(try !KeyChord.parse(text).isReservedForTextEditing, "\(text)") }
    }
}

struct KeymapTests {
    @Test func defaultsParseAndHaveNoCollisions() {
        let keymap = Keymap()
        #expect(keymap.warnings.isEmpty, "\(keymap.warnings)")
        #expect(keymap.command(for: KeyChord(.f5)) == .copy)
        #expect(keymap.command(for: KeyChord("b", .command)) == .expandCurrentFolder)
        #expect(keymap.command(for: KeyChord(.tab, .control)) == .switchTabInSamePanel)
        #expect(keymap.command(for: KeyChord("h", .option)) == .showHistory)
    }

    @Test func overrideReplacesAllDefaultsOfItsCommand() throws {
        let keymap = Keymap(overrides: [(.rename, [try KeyChord.parse("Cmd+E")])])
        #expect(keymap.chords(for: .rename) == [try KeyChord.parse("Cmd+E")])
        #expect(keymap.command(for: KeyChord(.f2)) == nil)
    }

    @Test func emptyOverrideUnbinds() {
        let keymap = Keymap(overrides: [(.openTerminal, [])])
        #expect(keymap.chords(for: .openTerminal).isEmpty)
        #expect(keymap.command(for: KeyChord("g", .command)) == nil)
    }

    @Test func reportsWhereEachCommandsKeysComeFrom() throws {
        let keymap = Keymap(overrides: [(.rename, [try KeyChord.parse("Cmd+E")]), (.openTerminal, [])])
        #expect(keymap.source(for: .rename) == .configFile)
        #expect(keymap.source(for: .openTerminal) == .configFile)
        #expect(keymap.source(for: .copy) == .default)
        #expect(keymap.source(for: .showShortcuts) == .default)
    }

    @Test func userBindingStealsChordFromDefaultWithWarning() {
        let keymap = Keymap(overrides: [(.refresh, [KeyChord(.f5)])])
        #expect(keymap.command(for: KeyChord(.f5)) == .refresh)
        #expect(!keymap.chords(for: .copy).contains(KeyChord(.f5)))
        #expect(keymap.warnings.count == 1)
    }
}

struct AppConfigTests {
    @Test func parsesShortcutsQuickAccessAndFlags() throws {
        let config = try AppConfig.parse("""
        shortcuts:
          systemInterception: false
          copy: F9
          rename: [Shift+F6, Cmd+E]
          openTerminal: []
          expandCurrentFolder: ~
        quickAccess:
          - { name: Projects, path: ~/src }
          - /tmp
        terminal: iTerm
        """)
        #expect(config.issues.isEmpty, "\(config.issues)")
        #expect(config.systemInterception == false)
        let keymap = config.keymap
        #expect(keymap.command(for: KeyChord(.f9)) == .copy)
        #expect(keymap.chords(for: .rename).map(\.description) == ["Shift+F6", "Cmd+E"])
        #expect(keymap.chords(for: .openTerminal).isEmpty)
        #expect(keymap.chords(for: .expandCurrentFolder).isEmpty)
        #expect(config.quickAccess == [QuickAccessItem(name: "Projects", path: "~/src"), QuickAccessItem(name: "tmp", path: "/tmp")])
        #expect(config.terminal == "iTerm")
    }

    @Test func badEntriesBecomeIssuesWithLineNumbers() throws {
        let config = try AppConfig.parse("""
        shortcuts:
          copy: F5
          noSuchCommand: F1
          move: Hyper+X
        colour: blue
        """)
        #expect(config.issues.map(\.line) == [3, 4, 5])
        // A binding whose keys all failed keeps the defaults.
        #expect(config.keymap.command(for: KeyChord(.f6)) == .move)
    }

    @Test func syntaxErrorThrowsWithLine() {
        #expect {
            _ = try AppConfig.parse("shortcuts:\n  copy: [F5\n  move: F6\n")
        } throws: { error in
            (error as? ConfigError)?.line != nil
        }
    }

    @Test func emptyFileMeansDefaults() throws {
        let config = try AppConfig.parse("")
        #expect(config.shortcutOverrides.isEmpty)
        #expect(config.systemInterception)
    }

    @Test func exampleConfigRoundTripsToTheDefaults() throws {
        let config = try AppConfig.parse(ConfigExample.text())
        #expect(config.issues.isEmpty, "\(config.issues)")
        let fromExample = config.keymap
        let defaults = Keymap()
        for command in Command.allCases {
            #expect(fromExample.chords(for: command) == defaults.chords(for: command), "\(command)")
        }
    }
}

struct DefaultKeymapTests {
    /// The Mac "delete" key (Backspace here) deletes, as in Finder; Left alone goes up.
    @Test func backspaceDeletesInsteadOfGoingUp() {
        let keymap = Keymap()
        #expect(keymap.command(for: KeyChord(.backspace)) == .delete)
        #expect(keymap.command(for: KeyChord(.backspace, .shift)) == .deletePermanently)
        #expect(keymap.command(for: KeyChord(.left)) == .stepOutOfFolder)
        #expect(keymap.command(for: KeyChord(.right)) == .stepIntoFolder)
        #expect(keymap.command(for: KeyChord(.enter)) == .goIntoCurrentFolder)
    }
}
