import AppKit
import ApplicationServices
import CatCore

/// Level-2 shortcut interception: a session event tap that sees keys before WindowServer and the
/// Dock act on them (Mission Control's Ctrl+arrows, the F3/F4 media functions, ...).
///
/// - Needs the Accessibility permission; without it the app silently stays on level 1 and the
///   UI shows a hint (`onStateChange`). Permission is polled, so granting it takes effect
///   without a restart.
/// - Enabled only while CatCommander is the active app, and only bound chords are swallowed -
///   through the same `KeyDispatcher` as level 1, so both levels agree on what a key does.
/// - The callback only looks the chord up and swallows; the command runs asynchronously on the
///   main queue (a failure inside a native callback would take the whole process down).
@MainActor
final class SystemKeyInterceptor {
    enum State: Equatable {
        /// Turned off in config.yaml.
        case disabled
        /// Waiting for the Accessibility permission (level 1 only meanwhile).
        case needsPermission
        case active
    }

    private let dispatcher: KeyDispatcher
    private(set) var state: State = .disabled {
        didSet { if oldValue != state { onStateChange?(state) } }
    }
    var onStateChange: ((State) -> Void)?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var permissionTimer: Timer?
    /// Key codes whose key-down we swallowed: their key-up must vanish too.
    private var swallowedKeyCodes: Set<Int64> = []
    private var observers: [NSObjectProtocol] = []

    private static let explainedKey = "explainedAccessibilityPermission"

    init(dispatcher: KeyDispatcher) {
        self.dispatcher = dispatcher
        let app = NotificationCenter.default
        observers.append(app.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTapEnabled() }
        })
        observers.append(app.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateTapEnabled() }
        })
    }

    /// Applies the config flag; asks for the permission once when it's missing.
    func setEnabled(_ enabled: Bool) {
        guard enabled else {
            removeTap()
            stopPolling()
            state = .disabled
            return
        }
        guard tap == nil else { return }
        if AccessibilityPermission.isGranted {
            installTap()
        } else {
            state = .needsPermission
            startPolling()
            if !UserDefaults.standard.bool(forKey: Self.explainedKey) {
                UserDefaults.standard.set(true, forKey: Self.explainedKey)
                // Once, after launch has finished and the window is up.
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.explainAndRequestPermission() }
                }
            }
        }
    }

    /// Shows why the permission is wanted, then lets macOS show its own prompt (which adds
    /// CatCommander to the Accessibility list and offers to open System Settings).
    func explainAndRequestPermission() {
        let alert = NSAlert()
        alert.messageText = "Let CatCommander intercept system shortcuts?"
        alert.informativeText = """
            Some keys never reach an app: Ctrl+arrows (Mission Control), F3/F4 without Fn, and others \
            the system takes first. With the Accessibility permission, CatCommander handles the keys \
            bound in its keymap while it is the active app - and only those.

            Without it, everything else still works. You can turn this off with \
            "systemInterception: false" in config.yaml.
            """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Not Now")
        alert.addButton(withTitle: "Open System Settings…")
        switch alert.runModal() {
        case .alertFirstButtonReturn: AccessibilityPermission.request()
        case .alertThirdButtonReturn: AccessibilityPermission.openSettings()
        default: break
        }
    }

    // MARK: - Permission polling

    private func startPolling() {
        guard permissionTimer == nil else { return }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, AccessibilityPermission.isGranted else { return }
                self.stopPolling()
                self.installTap()
            }
        }
    }

    private func stopPolling() {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    // MARK: - Tap

    private func installTap() {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: CGEventMask(mask), callback: systemKeyTapCallback,
                                          userInfo: userInfo) else {
            Log.shortcuts.error("Event tap could not be created; staying on in-app shortcuts only")
            state = .needsPermission
            startPolling()
            return
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        // The main run loop: the callback runs on the main thread, next to the dispatcher.
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        state = .active
        updateTapEnabled()
        Log.shortcuts.info("System-level shortcut interception active")
    }

    private func removeTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        runLoopSource = nil
        swallowedKeyCodes.removeAll()
    }

    /// The tap only runs while CatCommander is frontmost.
    private func updateTapEnabled() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: NSApp.isActive)
        if !NSApp.isActive { swallowedKeyCodes.removeAll() }
    }

    /// Decides for one tapped event whether to swallow it (true) or pass it on.
    fileprivate func shouldSwallow(typeRawValue: UInt32, keyCode: Int64, chord: KeyChord?) -> Bool {
        switch CGEventType(rawValue: typeRawValue) {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turns slow taps off; turn it back on (only matters while we're active).
            if let tap, NSApp.isActive { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        case .keyDown:
            guard NSApp.isActive, let chord,
                  let command = dispatcher.command(forKeyDownIn: NSApp.keyWindow, chord: chord) else { return false }
            swallowedKeyCodes.insert(keyCode)
            Log.shortcuts.debug("Tap \(chord.description, privacy: .public) → \(command.rawValue, privacy: .public)")
            let router = dispatcher.router
            DispatchQueue.main.async {
                MainActor.assumeIsolated { _ = router.perform(command, chord: chord) }
            }
            return true
        case .keyUp:
            return swallowedKeyCodes.remove(keyCode) != nil
        default:
            return false
        }
    }

    /// Top-row keys in their media/system role send their own key codes; inside CatCommander
    /// they mean the function key printed on them (TC users expect F3 to view, F4 to edit).
    nonisolated private static let topRowSpecialCodes: [Int64: NamedKey] = [
        160: .f3, // Mission Control
        131: .f4, // Launchpad
        177: .f4, // Spotlight
        176: .f5, // Dictation
        178: .f6, // Do Not Disturb
    ]

    nonisolated static func chord(for event: CGEvent) -> KeyChord? {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if let key = topRowSpecialCodes[code] {
            Log.shortcuts.debug("Tap: top-row key code \(code) read as \(key.rawValue, privacy: .public)")
            return KeyChord(key, KeyEventTranslator.modifiers(from: NSEvent.ModifierFlags(rawValue: UInt(event.flags.rawValue))))
        }
        guard let nsEvent = NSEvent(cgEvent: event) else { return nil }
        return KeyEventTranslator.chord(for: nsEvent)
    }
}

/// C callback for the event tap; runs on the main run loop. Only Sendable values cross into the
/// main-actor decision.
private func systemKeyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                  userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let interceptor = Unmanaged<SystemKeyInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
    let typeRawValue = type.rawValue
    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
    let chord = type == .keyDown ? SystemKeyInterceptor.chord(for: event) : nil
    let swallow = MainActor.assumeIsolated {
        interceptor.shouldSwallow(typeRawValue: typeRawValue, keyCode: keyCode, chord: chord)
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

/// The Accessibility permission the event tap needs: trust for every app, since the tap sees
/// keys whichever app is in front.
///
/// macOS 27.3 lets the user allow an app to control only chosen apps. There, `AXIsProcessTrusted`
/// is already true when one app is allowed, and the plain prompt no longer appears; both the check
/// and the request name the target, all applications
/// (`kAXTrustedCheckOptionTargetBundleIdentifier` = `kAXTrustedCheckTargetAllApplications`).
@MainActor
enum AccessibilityPermission {
    /// kAXTrustedCheckOptionPrompt, spelled out (the imported global isn't concurrency-safe).
    private static let promptKey = "AXTrustedCheckOptionPrompt"

    static var isGranted: Bool {
        if #available(macOS 27.3, *) {
            return AXIsProcessTrustedWithOptions(options(prompt: false))
        }
        return AXIsProcessTrusted()
    }

    /// Lets macOS ask the user (it adds CatCommander to the list and offers System Settings).
    static func request() {
        if #available(macOS 27.3, *) {
            _ = AXIsProcessTrustedWithOptions(options(prompt: true))
        } else {
            _ = AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary)
        }
    }

    @available(macOS 27.3, *)
    private static func options(prompt: Bool) -> CFDictionary {
        [kAXTrustedCheckOptionTargetBundleIdentifier as String: kAXTrustedCheckTargetAllApplications,
         promptKey: prompt] as CFDictionary
    }

    /// Privacy & Security > Accessibility, for when no prompt shows.
    static func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }
}
