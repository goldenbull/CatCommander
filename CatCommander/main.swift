import AppKit

// Explicit entry point instead of `@main` on the delegate: with no MainMenu nib/storyboard,
// NSApplicationMain has nothing to connect the delegate from, so it is wired up by hand here.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.mainMenu = MainMenu.build()
app.run()
