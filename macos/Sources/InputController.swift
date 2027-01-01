import Cocoa
import CoreGraphics
import ApplicationServices

final class InputController {
    static let shared = InputController()

    var onFocusChanged: ((Bool) -> Void)? // true = on tablet, false = on Mac

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private(set) var isOnTablet = false
    private var tabletWidth: Double = 2304.0
    private var tabletHeight: Double = 1440.0

    // Virtual cursor position tracked on the tablet for seamless right-edge return
    private var virtX: Double = 2300.0
    private var virtY: Double = 720.0
    private var edgePushAccum: Double = 0.0
    private var returnPushAccum: Double = 0.0

    // Trackpad continuous scroll accumulators (prevents jumpy scroll)
    private var scrollAccumY: Double = 0.0
    private var scrollAccumX: Double = 0.0

    // Active HID input state
    private var mouseButtonsMask: UInt8 = 0
    private var pressedHIDKeys: [UInt8] = []
    private var currentModifiers: UInt8 = 0

    // Cached leftmost display bounds
    private var leftmostScreenFrame: CGRect = CGRect(x: 0, y: 0, width: 1512, height: 982)

    private init() {}

    static func hasAccessibilityPermission(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func updateTabletResolution(width: Int, height: Int) {
        tabletWidth = Double(max(width, 600))
        tabletHeight = Double(max(height, 400))
    }

    @discardableResult
    func start() -> Bool {
        if eventTap != nil { return true }
        refreshScreenBounds()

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
        return true
    }

    func stop() {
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

    func refreshScreenBounds() {
        // CoreGraphics coordinate space: main display origin (0,0) at top-left, Y increases downward
        var displayCount: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &displayCount)
        guard displayCount > 0 else { return }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        CGGetActiveDisplayList(displayCount, &displays, &displayCount)

        var leftmost = CGDisplayBounds(CGMainDisplayID())
        for d in displays {
            let b = CGDisplayBounds(d)
            if b.minX < leftmost.minX {
                leftmost = b
            }
        }
        leftmostScreenFrame = leftmost
    }

    func toggleFocus() {
        if isOnTablet {
            forceReturnToMac()
        } else if NetworkManager.shared.isConnected {
            let loc = CGEvent(source: nil)?.location ?? CGPoint(x: leftmostScreenFrame.minX, y: leftmostScreenFrame.midY)
            enterTablet(fromMacY: loc.y)
        }
    }

    func pasteMacClipboardToTablet() {
        guard NetworkManager.shared.isConnected else { return }
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        NetworkManager.shared.send(WireProtocol.encodeTypeText(text))
    }

    func enterTablet(fromMacY macY: CGFloat) {
        guard !isOnTablet, NetworkManager.shared.isConnected else { return }
        refreshScreenBounds()
        isOnTablet = true
        edgePushAccum = 0
        returnPushAccum = 0
        scrollAccumX = 0
        scrollAccumY = 0
        mouseButtonsMask = 0
        pressedHIDKeys.removeAll()
        currentModifiers = 0

        let relY = max(0.0, min(1.0, Double((macY - leftmostScreenFrame.minY) / max(leftmostScreenFrame.height, 1.0))))
        virtX = tabletWidth - 4.0
        virtY = relY * tabletHeight

        // Lock and hide Mac cursor cleanly
        CGAssociateMouseAndMouseCursorPosition(boolean_t(0))
        CGDisplayHideCursor(CGMainDisplayID())
        // Park hidden Mac cursor away from edges so macOS hot corners don't trigger
        let center = CGPoint(x: leftmostScreenFrame.midX, y: leftmostScreenFrame.midY)
        CGWarpMouseCursorPosition(center)

        // Ask tablet for latest orientation/resolution and snap Android's cursor to right edge
        NetworkManager.shared.send(WireProtocol.encodeScreenQuery())
        NetworkManager.shared.send(WireProtocol.encodeEnterEdge(edge: WireProtocol.edgeRight, yNorm: UInt16(relY * 65535.0)))

        DispatchQueue.main.async {
            self.onFocusChanged?(true)
        }
    }

    func forceReturnToMac() {
        let wasOnTablet = isOnTablet
        isOnTablet = false
        edgePushAccum = 0
        returnPushAccum = 0
        scrollAccumX = 0
        scrollAccumY = 0
        mouseButtonsMask = 0
        pressedHIDKeys.removeAll()
        currentModifiers = 0

        // Always restore Mac cursor visibility & association (safety guarantee!)
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        CGDisplayShowCursor(CGMainDisplayID())

        if wasOnTablet {
            NetworkManager.shared.send(WireProtocol.encodeReleaseAll())
            refreshScreenBounds()
            let relY = max(0.05, min(0.95, virtY / max(tabletHeight, 1.0)))
            let targetY = leftmostScreenFrame.minY + CGFloat(relY) * leftmostScreenFrame.height
            let targetX = leftmostScreenFrame.minX + 10.0
            CGWarpMouseCursorPosition(CGPoint(x: targetX, y: targetY))

            DispatchQueue.main.async {
                self.onFocusChanged?(false)
            }
        }
    }

    // MARK: - Core CGEventTap Handler

    private func handleCGEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Auto-recover if macOS ever disables our tap on timeout
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Global hotkeys (work whether on Mac OR on Tablet!)
        if type == .keyDown {
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let flags = event.flags
            let ctrlOpt = flags.contains(.maskControl) && flags.contains(.maskAlternate) && !flags.contains(.maskCommand)

            // Ctrl + Option + Esc -> Emergency return to Mac
            if ctrlOpt && keyCode == 0x35 {
                forceReturnToMac()
                return nil
            }
            // Ctrl + Option + Tab -> Toggle Mac <-> Tablet
            if ctrlOpt && keyCode == 0x30 {
                toggleFocus()
                return nil
            }
            // Ctrl + Option + V -> Paste Mac clipboard onto Tablet
            if ctrlOpt && keyCode == 0x09 && (isOnTablet || NetworkManager.shared.isConnected) {
                pasteMacClipboardToTablet()
                return nil
            }
        }

        if !isOnTablet {
            return handleOnMacEvent(type: type, event: event)
        } else {
            return handleOnTabletEvent(type: type, event: event)
        }
    }

    private func handleOnMacEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        guard type == .mouseMoved || type == .leftMouseDragged else {
            return Unmanaged.passUnretained(event)
        }
        guard AppSettings.shared.enabled, NetworkManager.shared.isConnected else {
            edgePushAccum = 0
            return Unmanaged.passUnretained(event)
        }

        let loc = event.location
        let dx = Double(event.getIntegerValueField(.mouseEventDeltaX))

        // Detect cursor pressing against the LEFT edge of the leftmost Mac display
        // Ignore top 28px (menu bar / Apple icon) and bottom 10px (hot corner)
        let inSafeYBand = (loc.y > leftmostScreenFrame.minY + 28.0) && (loc.y < leftmostScreenFrame.maxY - 10.0)
        let atLeftEdge = loc.x <= leftmostScreenFrame.minX + 1.5

        if atLeftEdge && inSafeYBand && dx < 0 {
            edgePushAccum += abs(dx)
            if edgePushAccum >= AppSettings.shared.edgePushThreshold {
                enterTablet(fromMacY: loc.y)
                return nil
            }
        } else if !atLeftEdge || dx > 0 {
            edgePushAccum = 0
        }

        return Unmanaged.passUnretained(event)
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
            let scaledDX = rawDX * sens
            let scaledDY = rawDY * sens

            if scaledDX == 0 && scaledDY == 0 {
                return nil
            }

            // Update virtual cursor on tablet & detect right-edge return to Mac
            let nextX = virtX + scaledDX
            virtY = max(0.0, min(tabletHeight, virtY + scaledDY))

            if nextX > tabletWidth {
                virtX = tabletWidth
                returnPushAccum += (nextX - tabletWidth)
                if returnPushAccum >= max(10.0, AppSettings.shared.edgePushThreshold * 0.75) {
                    forceReturnToMac()
                    return nil
                }
            } else {
                virtX = max(0.0, nextX)
                returnPushAccum = 0
            }

            let sendDX = Int16(max(-30000, min(30000, Int(scaledDX.rounded()))))
            let sendDY = Int16(max(-30000, min(30000, Int(scaledDY.rounded()))))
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
        // Note: on macOS, positive point delta = scroll up (towards top of content) when natural scroll is enabled in macOS.
        // Android HID wheel: positive = scroll up (content moves down), negative = scroll down.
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
