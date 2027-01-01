import Foundation

final class AppSettings {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let enabled = "tabglide.enabled"
        static let sensitivity = "tabglide.sensitivity"
        static let scrollSpeed = "tabglide.scrollSpeed"
        static let naturalScroll = "tabglide.naturalScroll"
        static let cmdToCtrl = "tabglide.cmdToCtrl"
        static let edgeThreshold = "tabglide.edgeThreshold"
        static let lastIPs = "tabglide.lastIPs"
        static let manualIP = "tabglide.manualIP"
        static let showHUD = "tabglide.showHUD"
    }

    private init() {
        defaults.register(defaults: [
            Keys.enabled: true,
            Keys.sensitivity: 1.0,
            Keys.scrollSpeed: 1.0,
            Keys.naturalScroll: true,
            Keys.cmdToCtrl: true,
            Keys.edgeThreshold: 18.0,
            Keys.showHUD: true,
            Keys.lastIPs: [String](),
            Keys.manualIP: ""
        ])
    }

    var enabled: Bool {
        get { defaults.bool(forKey: Keys.enabled) }
        set { defaults.set(newValue, forKey: Keys.enabled) }
    }

    var sensitivity: Double {
        get { max(0.3, min(3.0, defaults.double(forKey: Keys.sensitivity))) }
        set { defaults.set(newValue, forKey: Keys.sensitivity) }
    }

    var scrollSpeed: Double {
        get { max(0.3, min(3.0, defaults.double(forKey: Keys.scrollSpeed))) }
        set { defaults.set(newValue, forKey: Keys.scrollSpeed) }
    }

    var naturalScroll: Bool {
        get { defaults.bool(forKey: Keys.naturalScroll) }
        set { defaults.set(newValue, forKey: Keys.naturalScroll) }
    }

    var cmdToCtrl: Bool {
        get { defaults.bool(forKey: Keys.cmdToCtrl) }
        set { defaults.set(newValue, forKey: Keys.cmdToCtrl) }
    }

    var edgePushThreshold: Double {
        get { max(2.0, min(80.0, defaults.double(forKey: Keys.edgeThreshold))) }
        set { defaults.set(newValue, forKey: Keys.edgeThreshold) }
    }

    var showHUD: Bool {
        get { defaults.bool(forKey: Keys.showHUD) }
        set { defaults.set(newValue, forKey: Keys.showHUD) }
    }

    var manualIP: String {
        get { defaults.string(forKey: Keys.manualIP) ?? "" }
        set { defaults.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.manualIP) }
    }

    var lastKnownIPs: [String] {
        get { defaults.stringArray(forKey: Keys.lastIPs) ?? [] }
        set { defaults.set(Array(newValue.prefix(8)), forKey: Keys.lastIPs) }
    }

    func rememberIP(_ ip: String) {
        guard !ip.isEmpty, ip != "127.0.0.1" else { return }
        var list = lastKnownIPs.filter { $0 != ip }
        list.insert(ip, at: 0)
        lastKnownIPs = Array(list.prefix(8))
    }
}
