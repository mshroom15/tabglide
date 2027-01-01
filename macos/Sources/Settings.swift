import Foundation

enum ToggleShortcut: String, CaseIterable {
    case optionBacktick = "option_backtick"
    case doubleRightOption = "double_right_option"
    case ctrlOptionTab = "ctrl_option_tab"
    case doubleRightCommand = "double_right_command"
    case optionSpace = "option_space"

    var label: String {
        switch self {
        case .optionBacktick:     return "⌥`  (Option + Backtick)"
        case .doubleRightOption:  return "Double-Tap Right ⌥ (Option)"
        case .ctrlOptionTab:      return "⌃⌥Tab  (Control + Option + Tab)"
        case .doubleRightCommand: return "Double-Tap Right ⌘ (Command)"
        case .optionSpace:        return "⌥Space  (Option + Space)"
        }
    }

    var shortLabel: String {
        switch self {
        case .optionBacktick:     return "⌥`"
        case .doubleRightOption:  return "2× Right ⌥"
        case .ctrlOptionTab:      return "⌃⌥Tab"
        case .doubleRightCommand: return "2× Right ⌘"
        case .optionSpace:        return "⌥Space"
        }
    }
}

final class AppSettings {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let toggleShortcut = "tabglide.toggleShortcut"
        static let sensitivity = "tabglide.sensitivity"
        static let scrollSpeed = "tabglide.scrollSpeed"
        static let naturalScroll = "tabglide.naturalScroll"
        static let cmdToCtrl = "tabglide.cmdToCtrl"
        static let lastIPs = "tabglide.lastIPs"
        static let manualIP = "tabglide.manualIP"
        static let showHUD = "tabglide.showHUD"
    }

    private init() {
        defaults.register(defaults: [
            Keys.toggleShortcut: ToggleShortcut.optionBacktick.rawValue,
            Keys.sensitivity: 1.0,
            Keys.scrollSpeed: 1.0,
            Keys.naturalScroll: true,
            Keys.cmdToCtrl: true,
            Keys.showHUD: true,
            Keys.lastIPs: [String](),
            Keys.manualIP: ""
        ])
    }

    var toggleShortcut: ToggleShortcut {
        get {
            let raw = defaults.string(forKey: Keys.toggleShortcut) ?? ToggleShortcut.optionBacktick.rawValue
            return ToggleShortcut(rawValue: raw) ?? .optionBacktick
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.toggleShortcut) }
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
