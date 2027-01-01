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
    private var accessibilityBannerItem: NSMenuItem!

    private var currentState: ConnectionState = .searching("Starting…")
    private var accessibilityTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupMenuBar()
        wireCallbacks()
        setupSleepHandlers()

        if !InputController.hasAccessibilityPermission(prompt: true) {
            accessibilityBannerItem.isHidden = false
            accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                if InputController.hasAccessibilityPermission(prompt: false) {
                    self?.accessibilityBannerItem.isHidden = true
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

    func applicationWillTerminate(_ notification: Notification) {
        InputController.shared.stop()
        NetworkManager.shared.stop()
    }

    private func setupSleepHandlers() {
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
    }

    private func wireCallbacks() {
        NetworkManager.shared.onStateChange = { [weak self] state in
            guard let self = self else { return }
            self.currentState = state
            self.refreshUI()
        }
        NetworkManager.shared.onDisconnected = { [weak self] in
            InputController.shared.forceReturnToMac()
            self?.refreshUI()
        }
        NetworkManager.shared.onTabletScreenUpdate = { w, h in
            InputController.shared.updateTabletResolution(width: w, height: h)
        }
        InputController.shared.onFocusChanged = { [weak self] onTablet in
            self?.refreshUI()
            let key = AppSettings.shared.toggleShortcut.shortLabel
            self?.hud.show(text: onTablet ? "← Controlling Tablet (\(key) to return)" : "MacBook Focus →")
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

        let pair = NSMenuItem(title: "Pair Wireless Debugging (IP + 6-Digit Code)…", action: #selector(pairWirelessADBAction), keyEquivalent: "")
        pair.target = self
        connMenu.addItem(pair)

        let manualIP = NSMenuItem(title: "Connect to Specific Tablet IP…", action: #selector(manualIPAction), keyEquivalent: "")
        manualIP.target = self
        connMenu.addItem(manualIP)

        let disableWirelessADB = NSMenuItem(title: "Turn Off Tablet Wireless Debugging (Hide Notification)", action: #selector(disableWirelessADBAction), keyEquivalent: "")
        disableWirelessADB.target = self
        connMenu.addItem(disableWirelessADB)

        connMenu.addItem(.separator())

        let diag = NSMenuItem(title: "Show Connection Log…", action: #selector(showDiagnosticsAction), keyEquivalent: "")
        diag.target = self
        connMenu.addItem(diag)

        connItem.submenu = connMenu
        menu.addItem(connItem)

        // Preferences submenu
        let prefItem = NSMenuItem(title: "Preferences", action: nil, keyEquivalent: "")
        let prefMenu = NSMenu()

        cmdToCtrlItem = NSMenuItem(title: "Smart Mac Shortcuts (Cmd → Ctrl, Ctrl → Meta)", action: #selector(toggleCmdToCtrl), keyEquivalent: "")
        cmdToCtrlItem.target = self
        cmdToCtrlItem.state = AppSettings.shared.cmdToCtrl ? .on : .off
        prefMenu.addItem(cmdToCtrlItem)

        naturalScrollItem = NSMenuItem(title: "Natural Trackpad Scroll", action: #selector(toggleNaturalScroll), keyEquivalent: "")
        naturalScrollItem.target = self
        naturalScrollItem.state = AppSettings.shared.naturalScroll ? .on : .off
        prefMenu.addItem(naturalScrollItem)

        hudItem = NSMenuItem(title: "Show Focus HUD Pill", action: #selector(toggleHUD), keyEquivalent: "")
        hudItem.target = self
        hudItem.state = AppSettings.shared.showHUD ? .on : .off
        prefMenu.addItem(hudItem)

        prefMenu.addItem(.separator())

        let sensSub = NSMenuItem(title: "Mouse Sensitivity", action: nil, keyEquivalent: "")
        let sensMenu = NSMenu()
        for (label, val) in [("Slow (0.6×)", 0.6), ("Normal (1.0×)", 1.0), ("Fast (1.4×)", 1.4), ("Very Fast (1.8×)", 1.8)] {
            let item = NSMenuItem(title: label, action: #selector(setSensitivity(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = val
            item.state = abs(AppSettings.shared.sensitivity - val) < 0.05 ? .on : .off
            sensMenu.addItem(item)
        }
        sensSub.submenu = sensMenu
        prefMenu.addItem(sensSub)

        prefItem.submenu = prefMenu
        menu.addItem(prefItem)

        menu.addItem(.separator())

        let tipItem = NSMenuItem(title: "Emergency Escape: ⌃⌥Esc  •  No Android APK Needed", action: nil, keyEquivalent: "")
        tipItem.isEnabled = false
        menu.addItem(tipItem)

        let quitItem = NSMenuItem(title: "Quit TabGlide", action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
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
        AppSettings.shared.toggleShortcut = preset
        shortcutMenu.items.forEach { $0.state = ($0 == sender) ? .on : .off }
        refreshUI()
        hud.show(text: "Swap shortcut: \(preset.shortLabel)")
    }

    @objc private func rescanNow() {
        NetworkManager.shared.triggerImmediateRescan()
    }

    @objc private func bootstrapADBAction() {
        statusLineItem.title = "○ Starting agent via ADB…"
        ADBManager.shared.autoBootstrap(forceRestart: true) { [weak self] res in
            DispatchQueue.main.async {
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

    @objc private func pairWirelessADBAction() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Pair Android Wireless Debugging"
        alert.informativeText = "No Android app is needed.\nOn your Galaxy Tab S9 FE:\nSettings → Developer options → Wireless debugging → Pair device with pairing code."
        alert.addButton(withTitle: "Pair & Start Agent")
        alert.addButton(withTitle: "Cancel")

        let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 320, height: 92))
        stack.orientation = .vertical
        stack.spacing = 8

        let pairField = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        pairField.placeholderString = "Pairing IP:Port (e.g. 192.168.10.140:37819)"

        let codeField = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        codeField.placeholderString = "6-digit Pairing Code (e.g. 482910)"

        let connField = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        connField.placeholderString = "Optional Connect IP:Port (leave blank for auto-mDNS)"

        stack.addArrangedSubview(pairField)
        stack.addArrangedSubview(codeField)
        stack.addArrangedSubview(connField)
        alert.accessoryView = stack

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        statusLineItem.title = "○ Pairing Wireless ADB…"
        ADBManager.shared.pairAndBootstrap(
            pairEndpoint: pairField.stringValue,
            pairingCode: codeField.stringValue,
            connectEndpoint: connField.stringValue.isEmpty ? nil : connField.stringValue
        ) { [weak self] res in
            DispatchQueue.main.async {
                if res.success {
                    self?.hud.show(text: "Paired & Agent Started!")
                    if let firstIP = res.candidateIPs.first {
                        NetworkManager.shared.connectDirect(host: firstIP)
                    } else if res.adbForwardReady {
                        NetworkManager.shared.connectDirect(host: "127.0.0.1")
                    }
                } else {
                    self?.showAlert(title: "Wireless ADB Pairing", message: res.message)
                }
            }
        }
    }

    @objc private func manualIPAction() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Connect to Specific Tablet IP"
        alert.informativeText = "Enter your tablet's IP address on the current Wi-Fi or hotspot (leave blank to clear):"
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = AppSettings.shared.manualIP
        field.placeholderString = "e.g. 192.168.10.140"
        alert.accessoryView = field

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let ip = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        AppSettings.shared.manualIP = ip
        if !ip.isEmpty {
            NetworkManager.shared.connectDirect(host: ip)
        }
    }

    @objc private func disableWirelessADBAction() {
        ADBManager.shared.disableWirelessDebugging { [weak self] ok, msg in
            DispatchQueue.main.async {
                if ok {
                    self?.hud.show(text: "Wireless Debugging OFF")
                } else {
                    self?.showAlert(title: "Wireless Debugging", message: msg)
                }
            }
        }
    }

    @objc private func showDiagnosticsAction() {
        let logs = NetworkManager.shared.recentLogs.joined(separator: "\n")
        let remembered = AppSettings.shared.lastKnownIPs.joined(separator: ", ")
        let msg = "Remembered IPs: \(remembered.isEmpty ? "(none)" : remembered)\n\nRecent Events:\n\(logs.isEmpty ? "(none yet)" : logs)"
        showAlert(title: "TabGlide Connection Log", message: msg)
    }

    @objc private func toggleCmdToCtrl() {
        AppSettings.shared.cmdToCtrl.toggle()
        cmdToCtrlItem.state = AppSettings.shared.cmdToCtrl ? .on : .off
    }

    @objc private func toggleNaturalScroll() {
        AppSettings.shared.naturalScroll.toggle()
        naturalScrollItem.state = AppSettings.shared.naturalScroll ? .on : .off
    }

    @objc private func toggleHUD() {
        AppSettings.shared.showHUD.toggle()
        hudItem.state = AppSettings.shared.showHUD ? .on : .off
    }

    @objc private func setSensitivity(_ sender: NSMenuItem) {
        guard let val = sender.representedObject as? Double else { return }
        AppSettings.shared.sensitivity = val
        sender.menu?.items.forEach { $0.state = ($0 == sender) ? .on : .off }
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
