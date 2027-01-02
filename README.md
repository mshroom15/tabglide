# TabGlide

**Universal Control for macOS + Android tablets** — seamlessly share your Mac's trackpad, mouse, and keyboard with an Android tablet over **5 GHz Wi-Fi, personal hotspots, or USB**, using Android's kernel **`/dev/uhid`** driver for a native hardware cursor and keyboard with **~1–4 ms latency**, **zero video streaming**, **no root**, and **no Android APK to install**.

---

## Tested Hardware & Compatibility

### Primary Tested Setup
- **Host (macOS):** MacBook M4 (Apple Silicon `arm64`, macOS 13+)
- **Target (Android):** Samsung Galaxy Tab S9 FE (`SM-X510`, One UI / Android, 2304×1440, tested in both Portrait & Landscape and normal One UI / Samsung DeX)
- **Tested Networks:** Home 5 GHz Wi-Fi, Mac Internet Sharing hotspot (`bridge100`), Galaxy Tab personal hotspot, third-party phone personal hotspot (e.g., Honor), and USB-C (`adb forward`)

### General Compatibility
- **Mac:** Any Apple Silicon Mac running macOS 13+ with Xcode Command Line Tools (`swiftc`), Go 1.22+, and `adb` (`brew install android-platform-tools`).
- **Android:** Most modern **Android 11+ ARM64** tablets and phones whose kernel exposes `/dev/uhid` to the `shell` user (the same kernel mechanism used by `scrcpy --mouse=uhid --keyboard=uhid`). No root access and no Android app installation are required.

---

## Why TabGlide Instead of Second-Monitor Apps?

Apple Universal Control and Samsung Multi Control are closed ecosystems that don't interoperate. Existing cross-platform workarounds usually fall into two flawed buckets:
1. **Virtual second-display apps** encode and stream 60 fps compressed video over Wi-Fi—resulting in artifacts, jitter, battery drain, and never feeling like a wired display.
2. **Play Store Accessibility remote apps** draw a fake cursor overlay and fake touch taps—breaking hover, smooth scroll, drag-and-drop, Samsung DeX, and password fields.

**TabGlide takes a different approach:**
- Streams **only raw binary HID packets** (5–9 bytes per event over `TCP_NODELAY`)—zero video encoding/decoding.
- Opens **`/dev/uhid`** on Android via a tiny static ARM64 daemon (`tabglide-agent`) pushed once per reboot via ADB, registering a **real kernel-level 5-button mouse (with vertical & horizontal scroll)** and **USB HID boot keyboard**.
- Uses an **instant keyboard shortcut toggle** (rather than error-prone screen-edge sliding, which drifts against Android's pointer acceleration).

---

## Full Functionality

### Native macOS Application (`/Applications/TabGlide.app`)
- **Self-contained `.app` bundle** with custom Retina `AppIcon.icns` and embedded `linux/arm64` `tabglide-agent` binary.
- **Native SwiftUI Control Center** (accessible from the menu bar or by opening TabGlide from `/Applications` / Spotlight) with live connection status, RTT latency readout, tablet resolution, sensitivity/scroll sliders, inline Wireless Debugging pairing, and live connection logs.
- **Single-instance menu-bar design:** Closing the Control Center window returns TabGlide cleanly to a lightweight menu-bar icon; opening TabGlide again brings the window forward without creating duplicates.
- **Launch at Login** via macOS `SMAppService.mainApp`.
- **Global Mac cursor hiding over movies & videos:** Uses WindowServer's `SetsCursorInBackground` property plus safe edge parking (avoiding Dock, Menu Bar, and Hot Corners) so the Mac cursor disappears completely while watching fullscreen video/movies on the MacBook and controlling the tablet—then returns to the exact pixel where you left it.

### Input & Pointer Features
- **Instant Shortcut Swapping** (1-click presets in menu bar or Control Center):
  - `⌥\`` (`Option + Backtick`) — *Default*
  - `Double-Tap Right ⌥` (Option)
  - `⌃⌥Tab` (`Control + Option + Tab`)
  - `Double-Tap Right ⌘` (Command)
  - `⌥Space` (`Option + Space`)
- **Emergency Return to Mac:** `⌃⌥Esc` always works unconditionally.
- **Mac Clipboard Paste to Tablet:** `⌃⌥V` types your current Mac clipboard text cleanly into the focused Android text field via the UHID keyboard (works in browsers, terminals, notes, and password fields without Android 14+ clipboard restrictions).
- **Smart Mac Shortcuts** *(ON by default, toggleable)*: Maps `Cmd` → `Ctrl` (so `Cmd+C/V/X/Z/A/T/W/L` work with Mac muscle memory on Android) and `Ctrl` → Android `Meta/Super` (`Ctrl+H` Home, `Ctrl+Tab` Recents, `Ctrl+Backspace` Back).
- **Smooth Trackpad & Mouse Scrolling:** Continuous two-finger MacBook trackpad vertical + horizontal (`AC Pan`) scrolling with fractional delta accumulation, configurable sensitivity & scroll speed, and natural scroll toggle.
- **Seamless Portrait & Landscape Rotation:** Because TabGlide sends relative HID deltas, Android rotates cursor axes, scrolling, and clicks automatically whenever you rotate the tablet—no reconnect needed.
- **Normal One UI & Samsung DeX:** Works natively in both modes. *(Note: Samsung does not expose an ADB shell toggle for standalone tablet DeX; toggle DeX anytime from the tablet's Quick Settings panel, or create a Samsung **Modes & Routines** rule to launch DeX when a physical keyboard connects.)*

### 4-Layer Wi-Fi, Hotspot & USB Auto-Discovery
ADB is **not** used to stream input—it is only used once per tablet reboot to launch `tabglide-agent` detached (`setsid`). After that, the daemon stays alive across Wi-Fi switches, hotspot changes, and sleep:

| Network Topology | How TabGlide Reconnects Automatically |
| --- | --- |
| **Home / Office 5 GHz Wi-Fi** | UDP broadcast beacons + direct unicast `TABGLIDE_PING` discovery (`< 1s`) |
| **Tablet Personal Hotspot** | Mac probes its default gateway IP (`netstat -rn`) directly |
| **Mac Internet Sharing (`bridge100`)** | Mac probes ARP neighbors (`arp -an`) + unicast subnet pings |
| **Phone Hotspot (e.g., Honor)** | Fast unicast UDP `/24` sweep (~1 ms) + ARP neighbor TCP connect (bypasses hotspot broadcast filtering) |
| **USB-C / Strict AP-Isolated Wi-Fi** | Automatic `adb forward tcp:48292 tcp:48292` tunnel fallback over `127.0.0.1` |
| **Switching Networks Live** | macOS `NWPathMonitor` triggers immediate rediscovery the instant Wi-Fi/hotspot changes |

---

## Common Concerns, Security & Limitations

| Topic | Details |
| --- | --- |
| **Do I need to install an Android APK?** | **No.** Everything runs from a single 2.6 MB static binary pushed to `/data/local/tmp/tabglide-agent` via ADB. Nothing is installed in Android's app drawer. |
| **Does Wireless Debugging have to stay ON?** | **No!** Once `tabglide-agent` is started, you can turn Wireless Debugging **OFF** immediately (either on the tablet or via TabGlide's **Turn Off Tablet Wireless Debugging** button) to dismiss Samsung's persistent notification. Android also auto-turns Wireless Debugging off when switching Wi-Fi networks, and `tabglide-agent` keeps working uninterrupted until the tablet reboots. |
| **What happens when the tablet reboots?** | Android clears background shell daemons on reboot, so after rebooting your tablet you simply toggle Wireless Debugging on once (or plug USB-C in for 2 seconds) and click **Start Agent via ADB**. |
| **Battery impact on the tablet** | **Negligible.** Measured live on Galaxy Tab S9 FE: **~4.7 MB RAM**, **~0% idle CPU**. Periodic UDP broadcasts pause completely while connected and back off to 12 s when idle while the kernel UDP listener sleeps at 0% CPU. |
| **Can my Mac mouse get stuck?** | Protected at multiple levels: all TCP writes run asynchronously off `CGEventTap` (Wi-Fi stalls can never freeze macOS input), a 750 ms watchdog verifies tap & connection health, a 6 s heartbeat auto-releases on Wi-Fi loss, macOS sleep/lock/quit unconditionally restore the cursor, and `⌃⌥Esc` forces instant return. |
| **Personal hotspot AP Client Isolation** | Most home routers and Honor/Android/Mac/Samsung hotspots allow device-to-device traffic. On locked-down public/hotel Wi-Fi or hotspots with strict **AP Client Isolation** enabled, direct Wi-Fi TCP is blocked by the router—plugging USB-C (or keeping ADB active) automatically falls back to `adb forward`. |
| **macOS Accessibility permission after rebuilding** | Because local builds are ad-hoc code-signed (`codesign --sign -`), macOS invalidates cached Accessibility approval when you rebuild the binary. If shortcuts stop responding after running `make install`, remove and re-add `/Applications/TabGlide.app` in **System Settings → Privacy & Security → Accessibility**. |
| **Network security scope** | TabGlide is designed for **trusted local Wi-Fi networks and personal hotspots** (unencrypted raw LAN TCP/UDP on ports `48291`/`48292` for minimum latency). Avoid leaving `tabglide-agent` running on untrusted public Wi-Fi networks; rebooting the tablet or running `adb shell pkill tabglide-agent` stops it immediately. |

---

## Architecture

```
┌──────────────────────────────────────────────┐        Local Wi-Fi / Hotspot / USB        ┌──────────────────────────────────────────┐
│           macOS Native App (arm64)           │                                           │       Android Tablet (No Root / No APK)    │
│          /Applications/TabGlide.app          │◄─── UDP :48291 (Beacon + Unicast Ping) ──►│     /data/local/tmp/tabglide-agent       │
│                                              │                                           │            (Static Go/arm64)             │
│  • SwiftUI Control Center & Menu Bar         │──── TCP :48292 (TCP_NODELAY raw HID) ────►│  • /dev/uhid Virtual 5-Button Mouse      │
│  • CGEventTap shortcut swap + non-blocking TX│◄─── 1.0 s Ping/Pong Heartbeat ────────────│  • /dev/uhid Virtual USB Boot Keyboard   │
│  • SetsCursorInBackground global hide        │                                           │  • Auto-releases all keys/buttons on drop│
│  • 4-layer Wi-Fi/Hotspot/ADB auto-discovery  │                                           │  • Zero-CPU idle listener (4.7 MB RAM)   │
└──────────────────────────────────────────────┘                                           └──────────────────────────────────────────┘
```

---

## Build & Install

### Prerequisites
- macOS 13+ on Apple Silicon with Xcode Command Line Tools (`xcode-select --install`)
- Go 1.22+ (`brew install go`)
- ADB (`brew install android-platform-tools`)
- Android 11+ tablet with **Developer options** enabled

### Install to `/Applications/TabGlide.app`
```bash
git clone https://github.com/mshroom15/tabglide.git
cd tabglide

# Run Go protocol & UHID ABI struct tests
make test

# Generate AppIcon.icns, cross-compile Android arm64 agent, build & install /Applications/TabGlide.app
make install

# Launch TabGlide (also searchable in Spotlight)
open /Applications/TabGlide.app
```

---

## First-Time Setup

1. **Grant macOS Accessibility Permission:**
   Open **System Settings → Privacy & Security → Accessibility** and enable **TabGlide** (`/Applications/TabGlide.app`).
2. **Start `tabglide-agent` on Your Tablet (once per tablet reboot):**
   - **Wireless Debugging (no cable):**
     1. On your tablet: **Settings → Developer options → Wireless debugging → ON → Pair device with pairing code**.
     2. Open TabGlide's **Control Center → Connection & ADB → Pair Wireless Debugging**, enter the Pairing `IP:Port` and 6-digit code, and click **Pair & Start**.
     3. *(Optional)* Click **Turn Off Wireless ADB** once connected to hide Android's notification.
   - **USB-C 2-Second Bootstrap:**
     Enable **USB debugging**, plug USB-C into your Mac for 2 seconds, click **Start Agent via ADB**, then unplug and use wirelessly.
3. **Swap & Go:**
   Press **`⌥\``** (or pick your preferred shortcut in the Control Center) to switch mouse & keyboard control between your MacBook and tablet.

---

## Project Structure

```
TabGlide/
├── Makefile                     # make test | make build | make install | make run
├── scripts/
│   ├── build.sh                 # Full pipeline: icon -> Go arm64 agent -> Swift app -> codesign -> /Applications
│   └── generate_icon.swift      # CoreGraphics Retina macOS AppIcon.icns generator
├── agent/                       # Static Go linux/arm64 daemon pushed to /data/local/tmp/
│   ├── main.go                  # TCP server, cached screen size/orientation, lifecycle
│   ├── uhid.go                  # /dev/uhid virtual 5-button mouse + boot keyboard + ASCII typer
│   ├── discovery.go             # Battery-friendly UDP beacon broadcaster + instant unicast responder
│   ├── protocol.go              # Binary wire framing (5–9 byte input packets)
│   ├── daemon_linux.go          # setsid daemonizer (survives ADB disconnect & network switches)
│   └── protocol_test.go         # Unit tests for Linux uhid_event ABI & protocol round-trips
└── macos/                       # Native Swift/SwiftUI macOS app
    ├── Info.plist
    └── Sources/
        ├── main.swift           # Single-instance launcher + termination cursor safety
        ├── AppDelegate.swift    # Menu bar controller, Focus HUD pill, system sleep/lock hooks
        ├── ControlCenterView.swift # Native SwiftUI Control Center + Launch at Login (SMAppService)
        ├── InputController.swift# CGEventTap shortcut swap, SetsCursorInBackground hide, smooth scroll, HID keymap
        ├── NetworkManager.swift # Non-blocking TX queue, 4-layer discovery, NWPathMonitor, TCP_NODELAY, heartbeat
        ├── ADBManager.swift     # USB + Wireless ADB mDNS auto-bootstrapper + Wireless ADB off toggle
        ├── Protocol.swift       # Binary encoder + macOS CGKeyCode -> USB HID Usage ID map
        └── Settings.swift       # UserDefaults preferences & shortcut presets
```

---

## Troubleshooting

- **Shortcuts don't fire after reinstalling:** Remove and re-add `/Applications/TabGlide.app` in **System Settings → Privacy & Security → Accessibility**.
- **Tablet not connecting after reboot:** Enable Wireless Debugging (or plug USB-C briefly) and click **Connection & ADB → Start Agent via ADB**.
- **Check live logs:** Open **Control Center → Connection & ADB → Connection Log**, or inspect the tablet daemon log via:
  ```bash
  adb shell cat /data/local/tmp/tabglide-agent.log
  ```
- **Stop the tablet agent manually:**
  ```bash
  adb shell pkill tabglide-agent
  ```

---

## License

MIT — see [LICENSE](LICENSE).
