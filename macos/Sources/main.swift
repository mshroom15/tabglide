import Cocoa
import Darwin

// Ensure cursor is ALWAYS restored even if killed via SIGINT/SIGTERM from terminal
private func handleTerminationSignal(_ sig: Int32) {
    CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
    CGDisplayShowCursor(CGMainDisplayID())
    _exit(0)
}

signal(SIGINT, handleTerminationSignal)
signal(SIGTERM, handleTerminationSignal)

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
