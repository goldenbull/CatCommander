import AppKit
import CatCore

/// Owns `config.yaml`: initial load, the regenerated `config.example.yaml`, and live reload.
///
/// Watches both the directory (editors such as vim save by writing a new file and renaming it
/// over the old one) and the file itself (in-place writes don't touch the directory). A reload
/// that fails to parse keeps the previous configuration.
@MainActor
final class ConfigManager {
    let location: ConfigLocation
    private(set) var config = AppConfig()

    /// Called after every successful (re)load.
    var onChange: ((AppConfig) -> Void)?
    /// Problems worth telling the user about (non-blocking banner).
    var onNotice: ((String) -> Void)?

    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var lastContents: Data?
    private var pendingReload: DispatchWorkItem?

    init(location: ConfigLocation) {
        self.location = location
    }

    /// First load at launch: a broken file falls back to the defaults.
    func start() {
        do {
            try location.ensureDirectoryExists()
            try ConfigExample.text().write(to: location.exampleFile, atomically: true, encoding: .utf8)
        } catch {
            Log.config.error("Cannot prepare config directory: \(error.localizedDescription, privacy: .public)")
        }
        reload(reason: "launch")
        watchDirectory()
        watchFile()
    }

    func reload(reason: String) {
        let contents = try? Data(contentsOf: location.configFile)
        lastContents = contents
        do {
            let loaded = try AppConfig.load(from: location.configFile)
            config = loaded
            Log.config.info("Config loaded (\(reason, privacy: .public)): \(loaded.shortcutOverrides.count) shortcut overrides, \(loaded.issues.count) issues")
            for warning in loaded.keymap.warnings {
                Log.config.notice("\(warning, privacy: .public)")
            }
            if !loaded.issues.isEmpty {
                onNotice?("config.yaml: " + loaded.issues.map(\.description).joined(separator: "; "))
            }
            onChange?(loaded)
        } catch let error as ConfigError {
            Log.config.error("\(error.description, privacy: .public)")
            onNotice?(error.description + (reason == "launch" ? " — using defaults" : " — keeping the previous configuration"))
        } catch {
            onNotice?("config.yaml: \(error.localizedDescription)")
        }
    }

    /// Opens config.yaml in the user's default editor for YAML, creating a stub first.
    func openConfigFile() {
        let file = location.configFile
        if !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
            let stub = """
            # CatCommander configuration. See config.example.yaml next to this file for every
            # command and its default keys. Changes apply as soon as the file is saved.

            shortcuts:

            """
            try? stub.write(to: file, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(file)
    }

    // MARK: - Watching

    private func watchDirectory() {
        directorySource = makeSource(path: location.directory.path(percentEncoded: false), events: .write)
    }

    /// (Re)attaches to the current config file; called again after renames and deletes.
    private func watchFile() {
        fileSource?.cancel()
        fileSource = makeSource(path: location.configFile.path(percentEncoded: false), events: [.write, .delete, .rename, .extend])
    }

    private func makeSource(path: String, events: DispatchSource.FileSystemEvent) -> DispatchSourceFileSystemObject? {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleReload() }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    /// Debounced: editors often produce several events per save.
    private func scheduleReload() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.watchFile()
                let contents = try? Data(contentsOf: self.location.configFile)
                guard contents != self.lastContents else { return }
                self.reload(reason: "file changed")
            }
        }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }
}
