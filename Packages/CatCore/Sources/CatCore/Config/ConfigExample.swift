/// Text of `config.example.yaml`: every command with its default keys, as a reference. It is
/// regenerated on each launch so it always matches the running version.
public enum ConfigExample {
    public static func text() -> String {
        var lines = [
            "# CatCommander configuration reference - regenerated on every launch, do not edit.",
            "# Copy the parts you want to change into config.yaml in this directory.",
            "#",
            "# Keys: modifiers Cmd, Ctrl, Opt (Alt), Shift joined with '+', e.g. Cmd+Shift+B.",
            "# Write shifted symbols as base key + Shift (Cmd+Shift+. rather than Cmd+>).",
            "# Named keys: " + NamedKey.allCases.map(\.rawValue).joined(separator: ", "),
            "# A command you list replaces all of its default keys; [] unbinds it.",
            "",
            "shortcuts:",
            "  # Intercept keys that macOS normally takes first (Mission Control, F3/F4 media keys).",
            "  # Needs the Accessibility permission; without it only app-level keys are captured.",
            "  systemInterception: true",
            "",
        ]
        for command in Command.allCases {
            let keys = DefaultKeymap.bindings[command] ?? []
            let value = keys.isEmpty ? "[]" : keys.count == 1 ? keys[0] : "[" + keys.joined(separator: ", ") + "]"
            lines.append("  \(command.rawValue): \(value)\(String(repeating: " ", count: max(1, 34 - command.rawValue.count)))# \(command.title)")
        }
        lines += [
            "",
            "# Folders in each panel's quick-access bar (mounted volumes are always added).",
            "# Omit to use the defaults: Home, Desktop, Documents, Downloads, Applications, /.",
            "# quickAccess:",
            "#   - { name: Home, path: ~ }",
            "#   - { name: Projects, path: ~/src }",
            "#   - /tmp",
            "",
        ]
        return lines.joined(separator: "\n")
    }
}
