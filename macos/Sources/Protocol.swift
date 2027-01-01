import Foundation
import CoreGraphics

enum WireProtocol {
    static let discoveryPort: UInt16 = 48291
    static let controlPort: UInt16 = 48292
    static let discoveryMagicAgent = "TABGLIDE1"
    static let discoveryMagicMac = "TABGLIDE_PING"

    // Client -> Agent
    static let msgMouseMove: UInt8 = 0x01
    static let msgMouseButton: UInt8 = 0x02
    static let msgMouseScroll: UInt8 = 0x03
    static let msgKeyReport: UInt8 = 0x04
    static let msgPing: UInt8 = 0x05
    static let msgReleaseAll: UInt8 = 0x06
    static let msgTypeText: UInt8 = 0x07
    static let msgEnterEdge: UInt8 = 0x08
    static let msgScreenQuery: UInt8 = 0x09

    // Agent -> Client
    static let msgHello: UInt8 = 0x81
    static let msgPong: UInt8 = 0x85

    static let edgeRight: UInt8 = 1
    static let edgeLeft: UInt8 = 2

    static func encodeMouseMove(dx: Int16, dy: Int16) -> Data {
        var bytes = [UInt8](repeating: 0, count: 5)
        bytes[0] = msgMouseMove
        let ux = UInt16(bitPattern: dx)
        let uy = UInt16(bitPattern: dy)
        bytes[1] = UInt8((ux >> 8) & 0xFF)
        bytes[2] = UInt8(ux & 0xFF)
        bytes[3] = UInt8((uy >> 8) & 0xFF)
        bytes[4] = UInt8(uy & 0xFF)
        return Data(bytes)
    }

    static func encodeMouseButton(mask: UInt8) -> Data {
        return Data([msgMouseButton, mask & 0x1F, 0])
    }

    static func encodeMouseScroll(vWheel: Int8, hPan: Int8) -> Data {
        return Data([msgMouseScroll, UInt8(bitPattern: vWheel), UInt8(bitPattern: hPan)])
    }

    static func encodeKeyReport(modifiers: UInt8, keys: [UInt8]) -> Data {
        var bytes = [UInt8](repeating: 0, count: 9)
        bytes[0] = msgKeyReport
        bytes[1] = modifiers
        bytes[2] = 0
        for i in 0..<min(6, keys.count) {
            bytes[3 + i] = keys[i]
        }
        return Data(bytes)
    }

    static func encodePing(seq: UInt32) -> Data {
        var bytes = [UInt8](repeating: 0, count: 5)
        bytes[0] = msgPing
        bytes[1] = UInt8((seq >> 24) & 0xFF)
        bytes[2] = UInt8((seq >> 16) & 0xFF)
        bytes[3] = UInt8((seq >> 8) & 0xFF)
        bytes[4] = UInt8(seq & 0xFF)
        return Data(bytes)
    }

    static func encodeReleaseAll() -> Data {
        return Data([msgReleaseAll])
    }

    static func encodeScreenQuery() -> Data {
        return Data([msgScreenQuery])
    }

    static func encodeEnterEdge(edge: UInt8, yNorm: UInt16) -> Data {
        return Data([
            msgEnterEdge,
            edge,
            UInt8((yNorm >> 8) & 0xFF),
            UInt8(yNorm & 0xFF)
        ])
    }

    static func encodeTypeText(_ text: String) -> Data {
        let utf8 = Array(text.utf8.prefix(8000))
        let len = UInt16(utf8.count)
        var bytes = [UInt8]()
        bytes.reserveCapacity(3 + utf8.count)
        bytes.append(msgTypeText)
        bytes.append(UInt8((len >> 8) & 0xFF))
        bytes.append(UInt8(len & 0xFF))
        bytes.append(contentsOf: utf8)
        return Data(bytes)
    }
}

/// Complete macOS Virtual KeyCode (Carbon/HIToolbox CGKeyCode) -> USB HID Keyboard Usage ID (Page 0x07)
enum HIDKeyMap {
    // HID Modifier bits (Byte 0 of boot keyboard report)
    static let modLeftCtrl: UInt8   = 0x01
    static let modLeftShift: UInt8  = 0x02
    static let modLeftAlt: UInt8    = 0x04
    static let modLeftGUI: UInt8    = 0x08
    static let modRightCtrl: UInt8  = 0x10
    static let modRightShift: UInt8 = 0x20
    static let modRightAlt: UInt8   = 0x40
    static let modRightGUI: UInt8   = 0x80

    static let macToHID: [UInt16: UInt8] = [
        // Letters
        0x00: 0x04, // A
        0x0B: 0x05, // B
        0x08: 0x06, // C
        0x02: 0x07, // D
        0x0E: 0x08, // E
        0x03: 0x09, // F
        0x05: 0x0A, // G
        0x04: 0x0B, // H
        0x22: 0x0C, // I
        0x26: 0x0D, // J
        0x28: 0x0E, // K
        0x25: 0x0F, // L
        0x2E: 0x10, // M
        0x2D: 0x11, // N
        0x1F: 0x12, // O
        0x23: 0x13, // P
        0x0C: 0x14, // Q
        0x0F: 0x15, // R
        0x01: 0x16, // S
        0x11: 0x17, // T
        0x20: 0x18, // U
        0x09: 0x19, // V
        0x0D: 0x1A, // W
        0x07: 0x1B, // X
        0x10: 0x1C, // Y
        0x06: 0x1D, // Z

        // Top row digits
        0x12: 0x1E, // 1
        0x13: 0x1F, // 2
        0x14: 0x20, // 3
        0x15: 0x21, // 4
        0x17: 0x22, // 5
        0x16: 0x23, // 6
        0x1A: 0x24, // 7
        0x1C: 0x25, // 8
        0x19: 0x26, // 9
        0x1D: 0x27, // 0

        // Control & editing
        0x24: 0x28, // Return
        0x35: 0x29, // Escape
        0x33: 0x2A, // Backspace (Delete)
        0x30: 0x2B, // Tab
        0x31: 0x2C, // Space
        0x1B: 0x2D, // -
        0x18: 0x2E, // =
        0x21: 0x2F, // [
        0x1E: 0x30, // ]
        0x2A: 0x31, // \
        0x29: 0x33, // ;
        0x27: 0x34, // '
        0x32: 0x35, // `
        0x2B: 0x36, // ,
        0x2F: 0x37, // .
        0x2C: 0x38, // /
        0x39: 0x39, // Caps Lock

        // Function keys
        0x7A: 0x3A, // F1
        0x78: 0x3B, // F2
        0x63: 0x3C, // F3
        0x76: 0x3D, // F4
        0x60: 0x3E, // F5
        0x61: 0x3F, // F6
        0x62: 0x40, // F7
        0x64: 0x41, // F8
        0x65: 0x42, // F9
        0x6D: 0x43, // F10
        0x67: 0x44, // F11
        0x6F: 0x45, // F12

        // Navigation
        0x73: 0x4A, // Home
        0x74: 0x4B, // Page Up
        0x75: 0x4C, // Forward Delete
        0x77: 0x4D, // End
        0x79: 0x4E, // Page Down
        0x7C: 0x4F, // Right Arrow
        0x7B: 0x50, // Left Arrow
        0x7D: 0x51, // Down Arrow
        0x7E: 0x52, // Up Arrow

        // Numpad
        0x4B: 0x54, // KP /
        0x43: 0x55, // KP *
        0x4E: 0x56, // KP -
        0x45: 0x57, // KP +
        0x4C: 0x58, // KP Enter
        0x53: 0x59, // KP 1
        0x54: 0x5A, // KP 2
        0x55: 0x5B, // KP 3
        0x56: 0x5C, // KP 4
        0x57: 0x5D, // KP 5
        0x58: 0x5E, // KP 6
        0x59: 0x5F, // KP 7
        0x5B: 0x60, // KP 8
        0x5C: 0x61, // KP 9
        0x52: 0x62, // KP 0
        0x41: 0x63, // KP .
        0x0A: 0x64  // ISO Non-US Backslash
    ]

    static func modifiersFromCGFlags(_ flags: CGEventFlags, cmdToCtrl: Bool) -> UInt8 {
        var mod: UInt8 = 0
        if flags.contains(.maskShift) { mod |= modLeftShift }
        if flags.contains(.maskAlternate) { mod |= modLeftAlt }
        if cmdToCtrl {
            // Smart Mac mode: Cmd -> Ctrl (Cmd+C/V/Z/A/T/W work intuitively), Ctrl -> Android Meta/Super (Ctrl+H Home, Ctrl+Tab Recents)
            if flags.contains(.maskCommand) { mod |= modLeftCtrl }
            if flags.contains(.maskControl) { mod |= modLeftGUI }
        } else {
            if flags.contains(.maskControl) { mod |= modLeftCtrl }
            if flags.contains(.maskCommand) { mod |= modLeftGUI }
        }
        return mod
    }
}
