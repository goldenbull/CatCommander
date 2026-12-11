import AppKit

/// Gives `KeyDispatcher` the first look at every key event, before AppKit's own handling
/// (menu key equivalents, window tab cycling with Ctrl+Tab, Cmd+. cancel, key-view Tab loop).
/// This is level 1 of shortcut interception and the single entry point for bound keys; the
/// system-level event tap (level 2) feeds the same dispatcher.
final class CatApplication: NSApplication {
    var keyDispatcher: KeyDispatcher?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let keyDispatcher,
           keyDispatcher.handle(event) || keyDispatcher.deliverToOtherWindow(event) {
            return
        }
        super.sendEvent(event)
    }
}
