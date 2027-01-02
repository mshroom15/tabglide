import SwiftUI
import Cocoa
import ServiceManagement

final class TabGlideStore: ObservableObject {
    static let shared = TabGlideStore()

    @Published var isConnected = false
    @Published var isOnTablet = false
    @Published var statusSummary = "Searching Wi-Fi & Hotspots…"
    @Published var deviceName = "No Tablet Connected"
    @Published var transportLabel = "—"
    @Published var rttText = "—"
    @Published var resolutionText = "—"
    @Published var hasAccessibility = false
    @Published var logs: [String] = []
    @Published var actionFeedback: String = ""

    @Published var toggleShortcut: ToggleShortcut {
        didSet {
            AppSettings.shared.toggleShortcut = toggleShortcut
            onSettingsChanged?()
        }
    }
    @Published var sensitivity: Double {
        didSet { AppSettings.shared.sensitivity = sensitivity }
    }
    @Published var scrollSpeed: Double {
        didSet { AppSettings.shared.scrollSpeed = scrollSpeed }
    }
    @Published var naturalScroll: Bool {
        didSet {
            AppSettings.shared.naturalScroll = naturalScroll
            onSettingsChanged?()
        }
    }
    @Published var cmdToCtrl: Bool {
        didSet {
            AppSettings.shared.cmdToCtrl = cmdToCtrl
            onSettingsChanged?()
        }
    }
    @Published var showHUD: Bool {
        didSet {
            AppSettings.shared.showHUD = showHUD
            onSettingsChanged?()
        }
    }
    @Published var manualIP: String {
        didSet { AppSettings.shared.manualIP = manualIP }
    }
    @Published var launchAtLogin: Bool = false
    @Published var selectedTab: Int = 0
    @Published var pairEndpoint: String = ""
    @Published var pairCode: String = ""
    @Published var connectEndpoint: String = ""
    @Published var busyADB: Bool = false

    var onSettingsChanged: (() -> Void)?

    private init() {
        let s = AppSettings.shared
        self.toggleShortcut = s.toggleShortcut
        self.sensitivity = s.sensitivity
        self.scrollSpeed = s.scrollSpeed
        self.naturalScroll = s.naturalScroll
        self.cmdToCtrl = s.cmdToCtrl
        self.showHUD = s.showHUD
        self.manualIP = s.manualIP
        self.hasAccessibility = InputController.hasAccessibilityPermission(prompt: false)
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            actionFeedback = launchAtLogin ? "Launch at Login enabled." : "Launch at Login disabled."
        } catch {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
            actionFeedback = "Launch at Login requires TabGlide to be in /Applications (\(error.localizedDescription))."
        }
        onSettingsChanged?()
    }

    func updateConnectionState(_ state: ConnectionState) {
        switch state {
        case .searching(let msg):
            isConnected = false
            statusSummary = msg
            deviceName = "Searching for Tablet…"
            transportLabel = "Wi-Fi / Hotspot / ADB"
            rttText = "—"
            resolutionText = "—"
        case .connected(let info, let rtt):
            isConnected = true
            deviceName = info.deviceName
            transportLabel = info.isTunnel ? "ADB Tunnel (127.0.0.1)" : info.host
            rttText = rtt > 0 ? String(format: "%.1f ms", rtt) : "ready"
            resolutionText = "\(info.screenW) × \(info.screenH)"
            statusSummary = "Connected · \(transportLabel)"
        }
        refreshLogs()
    }

    func refreshLogs() {
        logs = NetworkManager.shared.recentLogs
        hasAccessibility = InputController.hasAccessibilityPermission(prompt: false)
    }
}

struct ControlCenterView: View {
    @ObservedObject var store = TabGlideStore.shared

    var body: some View {
        VStack(spacing: 0) {
            headerCard
            if !store.hasAccessibility {
                accessibilityBanner
            }
            Picker("", selection: $store.selectedTab) {
                Text("Controls").tag(0)
                Text("Connection & ADB").tag(1)
                Text("About").tag(2)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)

            Divider()

            Group {
                if store.selectedTab == 0 {
                    controlsTab
                } else if store.selectedTab == 1 {
                    connectionTab
                } else {
                    aboutTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 500, height: 540)
        .onAppear {
            store.refreshLogs()
        }
    }

    private var headerCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(store.isConnected ? Color.green.opacity(0.16) : Color.orange.opacity(0.16))
                    .frame(width: 46, height: 46)
                Image(systemName: store.isOnTablet ? "arrow.left.arrow.right.circle.fill" : (store.isConnected ? "ipad.landscape" : "wifi.exclamationmark"))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(store.isConnected ? (store.isOnTablet ? .cyan : .green) : .orange)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(store.deviceName)
                        .font(.system(size: 15, weight: .semibold))
                    if store.isConnected {
                        Text(store.isOnTablet ? "TABLET FOCUS" : "MAC FOCUS")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((store.isOnTablet ? Color.cyan : Color.secondary).opacity(0.18))
                            .foregroundColor(store.isOnTablet ? .cyan : .secondary)
                            .clipShape(Capsule())
                    }
                }
                if store.isConnected {
                    Text("\(store.transportLabel)  •  \(store.rttText)  •  \(store.resolutionText)")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                } else {
                    Text(store.statusSummary)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            Button(action: { InputController.shared.toggleFocus() }) {
                Text(store.isOnTablet ? "Return to Mac" : "Swap (\(store.toggleShortcut.shortLabel))")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.borderedProminent)
            .disabled(!store.isConnected)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(Color(NSColor.controlBackgroundColor))
    }

    private var accessibilityBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text("Grant Accessibility permission so TabGlide can capture keyboard & mouse.")
                .font(.system(size: 12))
            Spacer()
            Button("Open Settings") {
                _ = InputController.hasAccessibilityPermission(prompt: true)
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }

    private var controlsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Input Switching") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Swap Shortcut")
                            Spacer()
                            Picker("", selection: $store.toggleShortcut) {
                                ForEach(ToggleShortcut.allCases, id: \.self) { preset in
                                    Text(preset.label).tag(preset)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 245)
                        }
                        HStack {
                            Text("Emergency Return to Mac")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("⌃⌥Esc")
                                .font(.system(.caption, design: .monospaced))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.15))
                                .cornerRadius(4)
                        }
                        HStack {
                            Text("Paste Mac Clipboard to Tablet")
                                .foregroundColor(.secondary)
                            Spacer()
                            Text("⌃⌥V")
                                .font(.system(.caption, design: .monospaced))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.15))
                                .cornerRadius(4)
                        }
                    }
                    .padding(6)
                }

                GroupBox("Pointer & Keyboard Feel") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Mouse Sensitivity")
                            Spacer()
                            Slider(value: $store.sensitivity, in: 0.4...2.5, step: 0.1)
                                .frame(width: 190)
                            Text(String(format: "%.1f×", store.sensitivity))
                                .font(.system(.caption, design: .monospaced))
                                .frame(width: 36, alignment: .trailing)
                        }
                        HStack {
                            Text("Scroll Speed")
                            Spacer()
                            Slider(value: $store.scrollSpeed, in: 0.4...2.5, step: 0.1)
                                .frame(width: 190)
                            Text(String(format: "%.1f×", store.scrollSpeed))
                                .font(.system(.caption, design: .monospaced))
                                .frame(width: 36, alignment: .trailing)
                        }
                        Divider()
                        Toggle("Smart Mac Shortcuts (Cmd → Ctrl, Ctrl → Android Meta)", isOn: $store.cmdToCtrl)
                        Toggle("Natural Trackpad Scroll Direction", isOn: $store.naturalScroll)
                        Toggle("Show Focus HUD Pill when Swapping", isOn: $store.showHUD)
                    }
                    .padding(6)
                }

                GroupBox("System") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Launch TabGlide at Login", isOn: Binding(
                            get: { store.launchAtLogin },
                            set: { store.setLaunchAtLogin($0) }
                        ))
                        if !store.actionFeedback.isEmpty {
                            Text(store.actionFeedback)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(6)
                }
            }
            .padding(18)
        }
    }

    private var connectionTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                GroupBox("Quick Actions") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Button("Scan Wi-Fi / Hotspots") {
                                store.actionFeedback = "Scanning local Wi-Fi & hotspots…"
                                NetworkManager.shared.triggerImmediateRescan()
                            }
                            Button(store.busyADB ? "Starting Agent…" : "Start Agent via ADB") {
                                runADBBootstrap()
                            }
                            .disabled(store.busyADB)

                            Spacer()

                            Button("Turn Off Wireless ADB") {
                                ADBManager.shared.disableWirelessDebugging { ok, msg in
                                    DispatchQueue.main.async {
                                        store.actionFeedback = msg
                                        store.refreshLogs()
                                    }
                                }
                            }
                            .help("Hides Android's persistent Wireless Debugging notification while keeping tabglide-agent running until reboot.")
                        }

                        HStack(spacing: 8) {
                            TextField("Direct Tablet IP (optional, e.g. 192.168.10.140)", text: $store.manualIP)
                                .textFieldStyle(.roundedBorder)
                            Button("Connect") {
                                let ip = store.manualIP.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !ip.isEmpty {
                                    store.actionFeedback = "Connecting to \(ip)…"
                                    NetworkManager.shared.connectDirect(host: ip)
                                }
                            }
                        }

                        if !store.actionFeedback.isEmpty {
                            Text(store.actionFeedback)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(6)
                }

                GroupBox("Pair Wireless Debugging (First-Time / After Reboot)") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Tablet: Settings → Developer options → Wireless debugging → Pair with pairing code. No Android app needed.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        HStack(spacing: 8) {
                            TextField("Pairing IP:Port", text: $store.pairEndpoint)
                                .textFieldStyle(.roundedBorder)
                            TextField("6-Digit Code", text: $store.pairCode)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 115)
                        }
                        HStack(spacing: 8) {
                            TextField("Optional Connect IP:Port (blank = auto)", text: $store.connectEndpoint)
                                .textFieldStyle(.roundedBorder)
                            Button("Pair & Start") {
                                runWirelessPair()
                            }
                            .disabled(store.busyADB || store.pairEndpoint.isEmpty || store.pairCode.isEmpty)
                        }
                    }
                    .padding(6)
                }

                GroupBox("Connection Log") {
                    VStack(alignment: .leading, spacing: 4) {
                        if store.logs.isEmpty {
                            Text("No events yet.")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.secondary)
                        } else {
                            ForEach(store.logs.suffix(10), id: \.self) { line in
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
            }
            .padding(18)
        }
    }

    private var aboutTab: some View {
        VStack(spacing: 12) {
            Spacer()
            if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 84, height: 84)
            }
            Text("TabGlide")
                .font(.system(size: 22, weight: .bold))
            Text("Version 1.0.0  •  Universal Control for macOS + Android")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Text("Streams native kernel /dev/uhid mouse & keyboard input over local Wi-Fi, personal hotspots, or USB with ~1–4 ms latency and zero video overhead.")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)

            HStack(spacing: 12) {
                Button("Open GitHub Repo") {
                    if let url = URL(string: "https://github.com/mshroom15/tabglide") {
                        NSWorkspace.shared.open(url)
                    }
                }
                Button("Check Accessibility") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            .padding(.top, 6)
            Spacer()
        }
        .padding(24)
    }

    private func runADBBootstrap() {
        store.busyADB = true
        store.actionFeedback = "Bootstrapping tabglide-agent via ADB…"
        ADBManager.shared.autoBootstrap(forceRestart: true) { res in
            DispatchQueue.main.async {
                store.busyADB = false
                store.actionFeedback = res.message
                if res.success {
                    if let ip = res.candidateIPs.first {
                        NetworkManager.shared.connectDirect(host: ip)
                    } else if res.adbForwardReady {
                        NetworkManager.shared.connectDirect(host: "127.0.0.1")
                    }
                }
                store.refreshLogs()
            }
        }
    }

    private func runWirelessPair() {
        store.busyADB = true
        store.actionFeedback = "Pairing Wireless Debugging…"
        let pe = store.pairEndpoint
        let pc = store.pairCode
        let ce = store.connectEndpoint
        ADBManager.shared.pairAndBootstrap(
            pairEndpoint: pe,
            pairingCode: pc,
            connectEndpoint: ce.isEmpty ? nil : ce
        ) { res in
            DispatchQueue.main.async {
                store.busyADB = false
                store.actionFeedback = res.message
                if res.success {
                    store.pairCode = ""
                    if let ip = res.candidateIPs.first {
                        NetworkManager.shared.connectDirect(host: ip)
                    } else if res.adbForwardReady {
                        NetworkManager.shared.connectDirect(host: "127.0.0.1")
                    }
                }
                store.refreshLogs()
            }
        }
    }
}

final class ControlCenterWindowController: NSWindowController, NSWindowDelegate {
    static let shared = ControlCenterWindowController()

    private init() {
        let hosting = NSHostingController(rootView: ControlCenterView())
        let win = NSWindow(contentViewController: hosting)
        win.title = "TabGlide"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.center()
        super.init(window: win)
        win.delegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    func showAndFocus() {
        TabGlideStore.shared.refreshLogs()
        NSApp.setActivationPolicy(.regular)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        // Return cleanly to pure menu-bar accessory mode when window is closed!
        NSApp.setActivationPolicy(.accessory)
    }
}
