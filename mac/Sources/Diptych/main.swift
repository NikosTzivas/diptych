import AppKit

// Optional argument: tablet IP (127.0.0.1 = USB).
let app = NSApplication.shared
let delegate = AppDelegate(initialHost: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : nil)
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
