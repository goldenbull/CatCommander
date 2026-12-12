/// The effective key bindings: defaults with user overrides merged on top.
///
/// An override replaces *all* default chords of its command (an empty list unbinds it). When
/// two commands claim the same chord, the user's binding wins over a default one; between two
/// user bindings the later one wins. Every such collision is reported in `warnings`.
public struct Keymap: Sendable {
    public private(set) var bindings: [Command: [KeyChord]] = [:]
    private var lookup: [KeyChord: Command] = [:]
    public private(set) var warnings: [String] = []
    /// Commands whose keys come from config.yaml rather than the defaults.
    public let overriddenCommands: Set<Command>

    public init(defaults: [Command: [KeyChord]] = DefaultKeymap.chords, overrides: [(Command, [KeyChord])] = []) {
        let overridden = Set(overrides.map(\.0))
        overriddenCommands = overridden
        // Defaults in declaration order for deterministic collision handling.
        for command in Command.allCases where !overridden.contains(command) {
            for chord in defaults[command] ?? [] { bind(chord, to: command, userBinding: false) }
        }
        for (command, chords) in overrides {
            bindings[command] = []
            for chord in chords { bind(chord, to: command, userBinding: true) }
        }
    }

    private mutating func bind(_ chord: KeyChord, to command: Command, userBinding: Bool) {
        if let previous = lookup[chord], previous != command {
            bindings[previous]?.removeAll { $0 == chord }
            warnings.append(userBinding
                ? "\(chord) is bound to \(command.rawValue); it no longer triggers \(previous.rawValue)"
                : "\(chord) is bound to both \(previous.rawValue) and \(command.rawValue) by default")
        }
        lookup[chord] = command
        if !(bindings[command]?.contains(chord) ?? false) {
            bindings[command, default: []].append(chord)
        }
    }

    public func command(for chord: KeyChord) -> Command? { lookup[chord] }

    public func chords(for command: Command) -> [KeyChord] { bindings[command] ?? [] }

    /// The chord shown in menus and tooltips.
    public func primaryChord(for command: Command) -> KeyChord? { chords(for: command).first }

    public var allBoundChords: Set<KeyChord> { Set(lookup.keys) }

    /// Where a command's keys come from. A default command can still lose a key to a
    /// config.yaml binding of another command; it stays `.default`.
    public func source(for command: Command) -> BindingSource {
        overriddenCommands.contains(command) ? .configFile : .default
    }
}

public enum BindingSource: Sendable {
    case `default`
    case configFile
}
