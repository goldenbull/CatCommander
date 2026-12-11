import Foundation

/// Where the user configuration lives: `$XDG_CONFIG_HOME/catcommander/` when that variable is set
/// to an absolute path, otherwise `~/.config/catcommander/`.
public struct ConfigLocation: Sendable, Equatable {
    public let directory: URL

    public var configFile: URL { directory.appending(path: "config.yaml") }
    public var exampleFile: URL { directory.appending(path: "config.example.yaml") }

    public init(directory: URL) {
        self.directory = directory
    }

    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> ConfigLocation {
        // The XDG spec says relative values are invalid and must be ignored.
        if let xdg = environment["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
            return ConfigLocation(directory: URL(filePath: xdg, directoryHint: .isDirectory)
                .appending(path: "catcommander", directoryHint: .isDirectory))
        }
        return ConfigLocation(directory: homeDirectory
            .appending(path: ".config", directoryHint: .isDirectory)
            .appending(path: "catcommander", directoryHint: .isDirectory))
    }

    public func ensureDirectoryExists() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}
