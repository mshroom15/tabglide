import Cocoa

/// Minimal floating HUD pill shown briefly when swapping between Mac and Tablet.
final class FocusHUD {
    private var panel: NSPanel?
    private var label: NSTextField?
    private var hideWorkItem: DispatchWorkItem?

    func show(text: String) {
        guard AppSettings.shared.showHUD else { return }
        DispatchQueue.main.async {
            self.ensurePanel()
            guard let panel = self.panel, let label = self.label else { return }
            label.stringValue = text
            label.sizeToFit()
            let w = max(190, label.frame.width + 40)
            let h: CGFloat = 42
            if let screen = NSScreen.main {
                let x = screen.frame.midX - w / 2
                let y = screen.frame.minY + 90
                panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
            }
            label.frame = NSRect(x: 20, y: 11, width: w - 40, height: 22)
            panel.alphaValue = 0.95
            panel.orderFrontRegardless()

            self.hideWorkItem?.cancel()
            let work = DispatchWorkItem { [weak panel] in
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.25
                    panel?.animator().alphaValue = 0
                } completionHandler: {
                    panel?.orderOut(nil)
                }
            }
            self.hideWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
        }
    }

    private func ensurePanel() {
        if panel != nil { return }
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 42),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.level = .statusBar
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 200, height: 42))
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 12
        bg.autoresizingMask = [.width, .height]

        let lbl = NSTextField(labelWithString: "")
        lbl.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        lbl.textColor = .labelColor
        lbl.alignment = .center

        bg.addSubview(lbl)
        p.contentView = bg
        self.panel = p
        self.label = lbl
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let hud = FocusHUD()

    private var statusLineItem: NSMenuItem!
    private var jumpItem: NSMenuItem!
    private var pasteItem: NSMenuItem!
    private var shortcutMenu: NSMenu!
    private var cmdToCtrlItem: NSMenuItem!
    private var naturalScrollItem: NSMenuItem!
    private var hudItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!
    private var accessibilityBannerItem: NSMenuItem!

    private var currentState: ConnectionState = .searching("Starting…")
    private var accessibilityTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenuBar()
        wireCallbacks()
        setupSystemObservers()

        let hasAX = InputController.hasAccessibilityPermission(prompt: true)
        TabGlideStore.shared.hasAccessibility = hasAX

        if !hasAX {
            accessibilityBannerItem.isHidden = false
            // Open Control Center on first launch if Accessibility still needs granting
            ControlCenterWindowController.shared.showAndFocus()
            accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                if InputController.hasAccessibilityPermission(prompt: false) {
                    self?.accessibilityBannerItem.isHidden = true
                    TabGlideStore.shared.hasAccessibility = true
                    self?.accessibilityTimer?.invalidate()
                    self?.accessibilityTimer = nil
                    _ = InputController.shared.start()
                }
            }
        } else {
            accessibilityBannerItem.isHidden = true
            _ = InputController.shared.start()
        }

        NetworkManager.shared.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        ControlCenterWindowController.shared.showAndFocus()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        InputController.shared.stop()
        NetworkManager.shared.stop()
    }

    private func setupSystemObservers() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { _ in
            InputController.shared.forceReturnToMac()
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { _ in
            InputController.shared.forceReturnToMac()
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("local.tabglide.openControlCenter"),
            object: nil,
            queue: .main
        ) { _ in
            ControlCenterWindowController.shared.showAndFocus()
        }
    }

    private func wireCallbacks() {
        NetworkManager.shared.onStateChange = { [weak self] state in
            guard let self = self else { return }
            self.currentState = state
            TabGlideStore.shared.updateConnectionState(state)
            self.refreshUI()
        }
        NetworkManager.shared.onDisconnected = { [weak self] in
            InputController.shared.forceReturnToMac()
            TabGlideStore.shared.isOnTablet = false
            self?.refreshUI()
        }
        NetworkManager.shared.onTabletScreenUpdate = { w, h in
            InputController.shared.updateTabletResolution(width: w, height: h)
        }
        InputController.shared.onFocusChanged = { [weak self] onTablet in
            TabGlideStore.shared.isOnTablet = onTablet
            self?.refreshUI()
            let key = AppSettings.shared.toggleShortcut.shortLabel
            self?.hud.show(text: onTablet ? "← Controlling Tablet (\(key) to return)" : "MacBook Focus →")
        }
        TabGlideStore.shared.onSettingsChanged = { [weak self] in
            self?.syncMenuCheckmarks()
            self?.refreshUI()
        }
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon(connected: false, onTablet: false)

        let menu = NSMenu()

        statusLineItem = NSMenuItem(title: "Searching Wi-Fi & Hotspots…", action: nil, keyEquivalent: "")
        statusLineItem.isEnabled = false
        menu.addItem(statusLineItem)

        accessibilityBannerItem = NSMenuItem(
            title: "⚠️ Grant Accessibility Permission (Click to Open Settings)",
            action: #selector(openAccessibilitySettings),
            keyEquivalent: ""
        )
        accessibilityBannerItem.target = self
        menu.addItem(accessibilityBannerItem)

        menu.addItem(.separator())

        let openCenter = NSMenuItem(title: "Open TabGlide Control Center…", action: #selector(openControlCenterAction), keyEquivalent: ",")
        openCenter.target = self
        menu.addItem(openCenter)

        jumpItem = NSMenuItem(title: "Swap to Tablet (\(AppSettings.shared.toggleShortcut.shortLabel))", action: #selector(toggleFocusAction), keyEquivalent: "")
        jumpItem.target = self
        menu.addItem(jumpItem)

        pasteItem = NSMenuItem(title: "Paste Mac Clipboard to Tablet (⌃⌥V)", action: #selector(pasteClipboardAction), keyEquivalent: "")
        pasteItem.target = self
        menu.addItem(pasteItem)

        // Swap Shortcut selector
        let shortcutItem = NSMenuItem(title: "Swap Shortcut", action: nil, keyEquivalent: "")
        shortcutMenu = NSMenu()
        for preset in ToggleShortcut.allCases {
            let item = NSMenuItem(title: preset.label, action: #selector(selectShortcut(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = preset.rawValue
            item.state = (AppSettings.shared.toggleShortcut == preset) ? .on : .off
            shortcutMenu.addItem(item)
        }
        shortcutItem.submenu = shortcutMenu
        menu.addItem(shortcutItem)

        menu.addItem(.separator())

        // Connection & Wireless ADB submenu
        let connItem = NSMenuItem(title: "Connection & Wireless ADB", action: nil, keyEquivalent: "")
        let connMenu = NSMenu()

        let rescan = NSMenuItem(title: "Scan Wi-Fi / Hotspots Now", action: #selector(rescanNow), keyEquivalent: "r")
        rescan.target = self
        connMenu.addItem(rescan)

        let bootstrap = NSMenuItem(title: "Start / Restart Agent via ADB (USB or Wi-Fi)", action: #selector(bootstrapADBAction), keyEquivalent: "")
        bootstrap.target = self
        connMenu.addItem(bootstrap)

        let disableWirelessADB = NSMenuItem(title: "Turn Off Tablet Wireless Debugging (Hide Notification)", action: #selector(disableWirelessADBAction), keyEquivalent: "")
        disableWirelessADB.target = self
        connMenu.addItem(disableWirelessADB)

        connMenu.addItem(.separator())

        let pair = NSMenuItem(title: "Pair Wireless Debugging…", action: #selector(openControlCenterAction), keyEquivalent: "")
        pair.target = self
        connMenu.addItem(pair)

        connItem.submenu = connMenu
        menu.addItem(connItem)

        // Preferences submenu
        let prefItem = NSMenuItem(title: "Preferences", action: nil, keyEquivalent: "")
        let prefMenu = NSMenu()

        cmdToCtrlItem = NSMenuItem(title: "Smart Mac Shortcuts (Cmd → Ctrl, Ctrl → Meta)", action: #selector(toggleCmdToCtrl), keyEquivalent: "")
        cmdToCtrlItem.target = self
        prefMenu.addItem(cmdToCtrlItem)

        naturalScrollItem = NSMenuItem(title: "Natural Trackpad Scroll", action: #selector(toggleNaturalScroll), keyEquivalent: "")
        naturalScrollItem.target = self
        prefMenu.addItem(naturalScrollItem)

        hudItem = NSMenuItem(title: "Show Focus HUD Pill", action: #selector(toggleHUD), keyEquivalent: "")
        hudItem.target = self
        prefMenu.addItem(hudItem)

        launchAtLoginItem = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLoginItem.target = self
        prefMenu.addItem(launchAtLoginItem)

        prefItem.submenu = prefMenu
        menu.addItem(prefItem)

        menu.addItem(.separator())

        let tipItem = NSMenuItem(title: "Emergency Escape: ⌃⌥Esc", action: nil, keyEquivalent: "")
        tipItem.isEnabled = false
        menu.addItem(tipItem)

        let quitItem = NSMenuItem(title: "Quit TabGlide", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        syncMenuCheckmarks()
    }

    private func syncMenuCheckmarks() {
        let store = TabGlideStore.shared
        cmdToCtrlItem?.state = store.cmdToCtrl ? .on : .off
        naturalScrollItem?.state = store.naturalScroll ? .on : .off
        hudItem?.state = store.showHUD ? .on : .off
        launchAtLoginItem?.state = store.launchAtLogin ? .on : .off
        shortcutMenu?.items.forEach { item in
            let raw = item.representedObject as? String
            item.state = (raw == store.toggleShortcut.rawValue) ? .on : .off
        }
    }

    private func updateStatusIcon(connected: Bool, onTablet: Bool) {
        guard let button = statusItem.button else { return }
        let symbolName: String
        if onTablet {
            symbolName = "ipad.landscape"
            button.title = " Tab"
        } else if connected {
            symbolName = "ipad.landscape"
            button.title = ""
        } else {
            symbolName = "wifi.exclamationmark"
            button.title = ""
        }
        if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "TabGlide") {
            img.isTemplate = true
            button.image = img
            button.imagePosition = .imageLeading
        } else {
            button.title = onTablet ? "Tab" : (connected ? "TG" : "TG…")
        }
        let key = AppSettings.shared.toggleShortcut.shortLabel
        button.toolTip = onTablet ? "TabGlide: Controlling Tablet (\(key) or ⌃⌥Esc to return)" : (connected ? "TabGlide: Connected (\(key) to swap)" : "TabGlide: Searching…")
    }

    private func refreshUI() {
        let onTablet = InputController.shared.isOnTablet
        let key = AppSettings.shared.toggleShortcut.shortLabel
        switch currentState {
        case .searching(let msg):
            statusLineItem.title = "○ \(msg)"
            jumpItem.isEnabled = false
            jumpItem.title = "Swap to Tablet (\(key))"
            pasteItem.isEnabled = false
            updateStatusIcon(connected: false, onTablet: false)
        case .connected(let info, let rtt):
            let transport = info.isTunnel ? "ADB Tunnel" : info.host
            let rttStr = rtt > 0 ? String(format: "%.1f ms", rtt) : "ready"
            statusLineItem.title = "● \(info.deviceName) (\(transport) · \(rttStr) · \(info.screenW)×\(info.screenH))"
            jumpItem.isEnabled = true
            jumpItem.title = onTablet ? "Return to Mac (\(key))" : "Swap to Tablet (\(key))"
            pasteItem.isEnabled = true
            updateStatusIcon(connected: true, onTablet: onTablet)
        }
    }

    // MARK: - Actions

    @objc private func openControlCenterAction() {
        ControlCenterWindowController.shared.showAndFocus()
    }

    @objc private func openAccessibilitySettings() {
        _ = InputController.hasAccessibilityPermission(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleFocusAction() {
        InputController.shared.toggleFocus()
    }

    @objc private func pasteClipboardAction() {
        InputController.shared.pasteMacClipboardToTablet()
    }

    @objc private func selectShortcut(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let preset = ToggleShortcut(rawValue: raw) else { return }
        TabGlideStore.shared.toggleShortcut = preset
        hud.show(text: "Swap shortcut: \(preset.shortLabel)")
    }

    @objc private func rescanNow() {
        NetworkManager.shared.triggerImmediateRescan()
    }

    @objc private func bootstrapADBAction() {
        statusLineItem.title = "○ Starting agent via ADB…"
        ADBManager.shared.autoBootstrap(forceRestart: true) { [weak self] res in
            DispatchQueue.main.async {
                TabGlideStore.shared.actionFeedback = res.message
                if res.success {
                    self?.hud.show(text: "Agent started on Tablet!")
                    if let firstIP = res.candidateIPs.first {
                        NetworkManager.shared.connectDirect(host: firstIP)
                    } else if res.adbForwardReady {
                        NetworkManager.shared.connectDirect(host: "127.0.0.1")
                    }
                } else {
                    self?.showAlert(title: "ADB Bootstrap", message: res.message)
                }
            }
        }
    }

    @objc private func disableWirelessADBAction() {
        ADBManager.shared.disableWirelessDebugging { [weak self] ok, msg in
            DispatchQueue.main.async {
                TabGlideStore.shared.actionFeedback = msg
                if ok {
                    self?.hud.show(text: "Wireless Debugging OFF")
                } else {
                    self?.showAlert(title: "Wireless Debugging", message: msg)
                }
            }
        }
    }

    @objc private func toggleCmdToCtrl() {
        TabGlideStore.shared.cmdToCtrl.toggle()
    }

    @objc private func toggleNaturalScroll() {
        TabGlideStore.shared.naturalScroll.toggle()
    }

    @objc private func toggleHUD() {
        TabGlideStore.shared.showHUD.toggle()
    }

    @objc private func toggleLaunchAtLogin() {
        TabGlideStore.shared.setLaunchAtLogin(!TabGlideStore.shared.launchAtLogin)
    }

    @objc private func quitAction() {
        NSApp.terminate(nil)
    }

    private func showAlert(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
