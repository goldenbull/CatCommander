import os

/// Unified-logging categories. View with Console.app or
/// `log stream --predicate 'subsystem == "com.catcommander.app"' --level debug`.
public enum Log {
    public static let subsystem = "com.catcommander.app"

    public static let app = Logger(subsystem: subsystem, category: "app")
    public static let config = Logger(subsystem: subsystem, category: "config")
    public static let shortcuts = Logger(subsystem: subsystem, category: "shortcuts")
    public static let fileSystem = Logger(subsystem: subsystem, category: "fileSystem")
    public static let ui = Logger(subsystem: subsystem, category: "ui")
}
