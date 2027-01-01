import Cocoa
import CoreGraphics
import ApplicationServices
import Darwin

final class InputController {
    static let shared = InputController()

    var onFocusChanged: ((Bool) -> Void)? // true = on tablet, false = on Mac

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var watchdogTimer: Timer?

    private(set) var isOnTablet = false
    private var cursorLocked = false
    private var savedMacCursorPos: CGPoint = CGPoint(x: 400, y: 400)

    // Swallow the matching keyUp of the shortcut that just toggled focus
    private var swallowNextKeyUpCode: UInt16?

    // Double-tap modifier detector (Right Option = 0x3D, Right Command = 0x36)
    private var lastModTapKeyCode: UInt16 = 0
    private var lastModTapReleaseTime: CFAbsoluteTime = 0
    private var modDownAloneKeyCode: UInt16?

    // Trackpad continuous scroll accumulators
    private var scrollAccumY: Double = 0.0
    private var scrollAccumX: Double = 0.0

    // Active HID input state
    private var mouseButtonsMask: UInt8 = 0
    private var pressedHIDKeys: [UInt8] = []
    private var currentModifiers: UInt8 = 0

    private init() {}

    static func hasAccessibilityPermission(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func updateTabletResolution(width: Int, height: Int) {
        // Kept for future use / telemetry
    }

    @discardableResult
    func start() -> Bool {
        if eventTap != nil { return true }

        // Allow our background menu-bar app to hide the macOS cursor globally over movies/videos/fullscreen apps
        enableBackgroundCursorControl()

        // Eliminate macOS's default 250ms post-warp input freeze!
        if let src = CGEventSource(stateID: .hidSystemState) {
            src.localEventsSuppressionInterval = 0.0
        }

        let mask: CGEventMask =
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue)

        let selfPtr = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                let controller = Unmanaged<InputController>.fromOpaque(refcon).takeUnretainedValue()
                return controller.handleCGEvent(type: type, event: event)
            },
            userInfo: selfPtr
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source

        // Safety watchdog: ensures tap stays alive and cursor NEVER gets stuck if connection drops
        watchdogTimer?.invalidate()
        watchdogTimer = Timer.scheduledTimer(withTimeInterval: 0.75, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if let tap = self.eventTap, !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            if self.isOnTablet && !NetworkManager.shared.isConnected {
                self.forceReturnToMac()
            }
            if !self.isOnTablet && self.cursorLocked {
                self.unlockMacCursor()
            }
        }
        return true
    }

    func stop() {
        watchdogTimer?.invalidate()
        watchdogTimer = nil
        forceReturnToMac()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    func toggleFocus() {
        if isOnTablet {
            forceReturnToMac()
        } else if NetworkManager.shared.isConnected {
            enterTablet()
        }
    }

    func pasteMacClipboardToTablet() {
        guard NetworkManager.shared.isConnected else { return }
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        NetworkManager.shared.send(WireProtocol.encodeTypeText(text))
    }

    /// Enables `SetsCursorInBackground` on WindowServer (same mechanism used by Synergy/Deskflow)
    /// so `CGDisplayHideCursor` actually hides the cursor globally over Safari/Chrome/VLC/fullscreen movies.
    private func enableBackgroundCursorControl() {
        guard let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY) else { return }
        typealias MainConnFn = @convention(c) () -> UInt32
        typealias SetPropFn = @convention(c) (UInt32, UInt32, CFString, CFTypeRef) -> Int32
        guard let mainSym = dlsym(handle, "CGSMainConnectionID"),
              let propSym = dlsym(handle, "CGSSetConnectionProperty") else { return }
        let getMainConn = unsafeBitCast(mainSym, to: MainConnFn.self)
        let setProp = unsafeBitCast(propSym, to: SetPropFn.self)
        let cid = getMainConn()
        _ = setProp(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }

    private func lockMacCursor() {
        guard !cursorLocked else { return }
        savedMacCursorPos = CGEvent(source: nil)?.location ?? savedMacCursorPos
        cursorLocked = true

        // Park off the middle of any video (far right edge, middle height — avoids Dock, Menu Bar, and all 4 Hot Corners)
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let parkPoint = CGPoint(x: bounds.maxX - 1.0, y: bounds.midY)
        CGWarpMouseCursorPosition(parkPoint)

        // Lock cursor position & hide globally over all foreground apps and videos
        CGAssociateMouseAndMouseCursorPosition(boolean_t(0))
        CGDisplayHideCursor(CGMainDisplayID())
    }

    private func unlockMacCursor() {
        if cursorLocked {
            cursorLocked = false
            CGDisplayShowCursor(CGMainDisplayID())
        }
        // Always re-associate unconditionally for safety
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
    }

    func enterTablet() {
        guard !isOnTablet, NetworkManager.shared.isConnected else { return }
        isOnTablet = true
        scrollAccumX = 0
        scrollAccumY = 0
        mouseButtonsMask = 0
        pressedHIDKeys.removeAll()
        currentModifiers = 0

        lockMacCursor()
        NetworkManager.shared.send(WireProtocol.encodeReleaseAll())

        DispatchQueue.main.async {
            self.onFocusChanged?(true)
        }
    }

    func forceReturnToMac() {
        let wasOnTablet = isOnTablet
        isOnTablet = false
        scrollAccumX = 0
        scrollAccumY = 0
        mouseButtonsMask = 0
        pressedHIDKeys.removeAll()
        currentModifiers = 0

        unlockMacCursor()

        if wasOnTablet {
            NetworkManager.shared.send(WireProtocol.encodeReleaseAll())
            // Restore Mac cursor cleanly to the exact spot where you left it
            CGWarpMouseCursorPosition(savedMacCursorPos)
            DispatchQueue.main.async {
                self.onFocusChanged?(false)
            }
        }
    }

    // MARK: - Core CGEventTap Handler (100% Non-Blocking!)

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Swallow leftover keyUp from our own toggle hotkey
        if type == .keyUp {
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            if swallowNextKeyUpCode == keyCode {
                swallowNextKeyUpCode = nil
                return nil
            }
        }

        // Cancel any pending double-tap modifier sequence if another key was pressed
        if type == .keyDown {
            modDownAloneKeyCode = nil
        }

        // Handle double-tap Right Option / Right Command toggle shortcuts
        if type == .flagsChanged {
            if checkDoubleTapToggle(event: event) {
                toggleFocus()
                return nil
            }
        }

        // Handle key-combo global shortcuts (work on BOTH Mac and Tablet!)
        if type == .keyDown {
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let flags = event.flags
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

            // Always-available emergency escape: Ctrl + Option + Esc
            if flags.contains(.maskControl) && flags.contains(.maskAlternate) && !flags.contains(.maskCommand) && keyCode == 0x35 {
                swallowNextKeyUpCode = keyCode
                forceReturnToMac()
                return nil
            }

            // Clipboard paste: Ctrl + Option + V
            if !isRepeat && flags.contains(.maskControl) && flags.contains(.maskAlternate) && !flags.contains(.maskCommand) && keyCode == 0x09 {
                if NetworkManager.shared.isConnected {
                    swallowNextKeyUpCode = keyCode
                    pasteMacClipboardToTablet()
                    return nil
                }
            }

            // Configured Swap Shortcut
            if !isRepeat && matchesKeyComboToggle(keyCode: keyCode, flags: flags) {
                if isOnTablet || NetworkManager.shared.isConnected {
                    swallowNextKeyUpCode = keyCode
                    toggleFocus()
                    return nil
                }
            }
        }

        // When on Mac, pass every normal event straight through untouched!
        if !isOnTablet {
            return Unmanaged.passUnretained(event)
        }

        return handleOnTabletEvent(type: type, event: event)
    }

    private func matchesKeyComboToggle(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        let ctrl = flags.contains(.maskControl)
        let opt = flags.contains(.maskAlternate)
        let cmd = flags.contains(.maskCommand)
        let shift = flags.contains(.maskShift)

        switch AppSettings.shared.toggleShortcut {
        case .optionBacktick:
            // Backtick / ~ keyCode = 0x32 (and ISO § = 0x0A)
            return opt && !ctrl && !cmd && !shift && (keyCode == 0x32 || keyCode == 0x0A)
        case .ctrlOptionTab:
            return ctrl && opt && !cmd && !shift && keyCode == 0x30
        case .optionSpace:
            return opt && !ctrl && !cmd && !shift && keyCode == 0x31
        case .doubleRightOption, .doubleRightCommand:
            return false
        }
    }

    private func checkDoubleTapToggle(event: CGEvent) -> Bool {
        let shortcut = AppSettings.shared.toggleShortcut
        let targetKey: UInt16
        let targetFlag: CGEventFlags
        switch shortcut {
        case .doubleRightOption:
            targetKey = 0x3D // Right Option
            targetFlag = .maskAlternate
        case .doubleRightCommand:
            targetKey = 0x36 // Right Command
            targetFlag = .maskCommand
        default:
            return false
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        guard keyCode == targetKey else {
            modDownAloneKeyCode = nil
            return false
        }

        let flags = event.flags
        let isDown = flags.contains(targetFlag)
        let otherMods = flags.intersection([.maskControl, .maskShift, .maskAlternate, .maskCommand]).subtracting(targetFlag)
        if !otherMods.isEmpty {
            modDownAloneKeyCode = nil
            return false
        }

        let now = CFAbsoluteTimeGetCurrent()
        if isDown {
            modDownAloneKeyCode = targetKey
        } else if modDownAloneKeyCode == targetKey {
            modDownAloneKeyCode = nil
            if lastModTapKeyCode == targetKey && (now - lastModTapReleaseTime) < 0.32 {
                lastModTapKeyCode = 0
                lastModTapReleaseTime = 0
                return isOnTablet || NetworkManager.shared.isConnected
            } else {
                lastModTapKeyCode = targetKey
                lastModTapReleaseTime = now
            }
        }
        return false
    }

    private func handleOnTabletEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        guard NetworkManager.shared.isConnected else {
            forceReturnToMac()
            return Unmanaged.passUnretained(event)
        }

        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let rawDX = Double(event.getIntegerValueField(.mouseEventDeltaX))
            let rawDY = Double(event.getIntegerValueField(.mouseEventDeltaY))
            let sens = AppSettings.shared.sensitivity
            let sendDX = Int16(max(-30000, min(30000, Int((rawDX * sens).rounded()))))
            let sendDY = Int16(max(-30000, min(30000, Int((rawDY * sens).rounded()))))
            if sendDX != 0 || sendDY != 0 {
                NetworkManager.shared.send(WireProtocol.encodeMouseMove(dx: sendDX, dy: sendDY))
            }
            return nil

        case .leftMouseDown:
            mouseButtonsMask |= 0x01
            NetworkManager.shared.send(WireProtocol.encodeMouseButton(mask: mouseButtonsMask))
            return nil

        case .leftMouseUp:
            mouseButtonsMask &= ~0x01
            NetworkManager.shared.send(WireProtocol.encodeMouseButton(mask: mouseButtonsMask))
            return nil

        case .rightMouseDown:
            mouseButtonsMask |= 0x02
            NetworkManager.shared.send(WireProtocol.encodeMouseButton(mask: mouseButtonsMask))
            return nil

        case .rightMouseUp:
            mouseButtonsMask &= ~0x02
            NetworkManager.shared.send(WireProtocol.encodeMouseButton(mask: mouseButtonsMask))
            return nil

        case .otherMouseDown:
            let btn = event.getIntegerValueField(.mouseEventButtonNumber)
            if btn == 2 { mouseButtonsMask |= 0x04 }
            else if btn == 3 { mouseButtonsMask |= 0x08 }
            else if btn == 4 { mouseButtonsMask |= 0x10 }
            NetworkManager.shared.send(WireProtocol.encodeMouseButton(mask: mouseButtonsMask))
            return nil

        case .otherMouseUp:
            let btn = event.getIntegerValueField(.mouseEventButtonNumber)
            if btn == 2 { mouseButtonsMask &= ~0x04 }
            else if btn == 3 { mouseButtonsMask &= ~0x08 }
            else if btn == 4 { mouseButtonsMask &= ~0x10 }
            NetworkManager.shared.send(WireProtocol.encodeMouseButton(mask: mouseButtonsMask))
            return nil

        case .scrollWheel:
            handleScrollEvent(event)
            return nil

        case .keyDown:
            let macCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            currentModifiers = HIDKeyMap.modifiersFromCGFlags(event.flags, cmdToCtrl: AppSettings.shared.cmdToCtrl)
            if let hid = HIDKeyMap.macToHID[macCode] {
                if !pressedHIDKeys.contains(hid) && pressedHIDKeys.count < 6 {
                    pressedHIDKeys.append(hid)
                }
                NetworkManager.shared.send(WireProtocol.encodeKeyReport(modifiers: currentModifiers, keys: pressedHIDKeys))
            }
            return nil

        case .keyUp:
            let macCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            currentModifiers = HIDKeyMap.modifiersFromCGFlags(event.flags, cmdToCtrl: AppSettings.shared.cmdToCtrl)
            if let hid = HIDKeyMap.macToHID[macCode] {
                pressedHIDKeys.removeAll { $0 == hid }
                NetworkManager.shared.send(WireProtocol.encodeKeyReport(modifiers: currentModifiers, keys: pressedHIDKeys))
            }
            return nil

        case .flagsChanged:
            let newMods = HIDKeyMap.modifiersFromCGFlags(event.flags, cmdToCtrl: AppSettings.shared.cmdToCtrl)
            if newMods != currentModifiers {
                currentModifiers = newMods
                NetworkManager.shared.send(WireProtocol.encodeKeyReport(modifiers: currentModifiers, keys: pressedHIDKeys))
            }
            return nil

        default:
            return nil
        }
    }

    private func handleScrollEvent(_ event: CGEvent) {
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        let speed = AppSettings.shared.scrollSpeed
        let dirSign: Double = AppSettings.shared.naturalScroll ? 1.0 : -1.0

        var vSteps: Int = 0
        var hSteps: Int = 0

        if isContinuous {
            let py = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)) * speed * dirSign
            let px = Double(event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2)) * speed * (-dirSign)
            let pixelsPerStep = 14.0
            scrollAccumY += py
            scrollAccumX += px
            while scrollAccumY >= pixelsPerStep { vSteps += 1; scrollAccumY -= pixelsPerStep }
            while scrollAccumY <= -pixelsPerStep { vSteps -= 1; scrollAccumY += pixelsPerStep }
            while scrollAccumX >= pixelsPerStep { hSteps += 1; scrollAccumX -= pixelsPerStep }
            while scrollAccumX <= -pixelsPerStep { hSteps -= 1; scrollAccumX += pixelsPerStep }
        } else {
            let ly = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis1)) * speed * dirSign
            let lx = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis2)) * speed * (-dirSign)
            vSteps = Int(ly.rounded())
            hSteps = Int(lx.rounded())
        }

        if vSteps != 0 || hSteps != 0 {
            let vClamped = Int8(max(-120, min(120, vSteps)))
            let hClamped = Int8(max(-120, min(120, hSteps)))
            NetworkManager.shared.send(WireProtocol.encodeMouseScroll(vWheel: vClamped, hPan: hClamped))
        }
    }
}
