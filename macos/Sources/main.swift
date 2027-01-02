import Cocoa
import Darwin

// Single-instance check: if TabGlide is already running, ask it to open its Control Center window and exit.
let myBundleID = Bundle.main.bundleIdentifier ?? "local.tabglide.macos"
let existing = NSRunningApplication.runningApplications(withBundleIdentifier: myBundleID).filter {
    $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
}
if !existing.isEmpty {
    DistributedNotificationCenter.default().post(
        name: Notification.Name("local.tabglide.openControlCenter"),
        object: nil
    )
    existing.first?.activate(options: [.activateAllWindows])
    exit(0)
}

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
