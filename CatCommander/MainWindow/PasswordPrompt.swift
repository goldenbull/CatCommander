import AppKit

/// Asks for an archive password in a sheet on the main window.
@MainActor
enum PasswordPrompt {
    static func ask(for name: String, wrongPassword: Bool, in window: NSWindow?) async -> String? {
        let alert = NSAlert()
        alert.messageText = wrongPassword ? "Wrong password for “\(name)”" : "“\(name)” is encrypted"
        alert.informativeText = wrongPassword ? "Try again." : "Enter the password to open it. It's remembered until CatCommander quits."
        alert.alertStyle = wrongPassword ? .warning : .informational
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field

        let response: NSApplication.ModalResponse
        if let window, window.attachedSheet == nil {
            response = await alert.beginSheetModal(for: window)
        } else {
            response = alert.runModal()
        }
        guard response == .alertFirstButtonReturn, !field.stringValue.isEmpty else { return nil }
        return field.stringValue
    }
}
