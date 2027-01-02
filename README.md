# TabGlide

**Universal Control for macOS + Android tablets** — seamlessly glide your Mac's mouse/trackpad and keyboard onto an Android tablet (tested for Apple Silicon Mac + Samsung Galaxy Tab S9 FE) over local Wi-Fi or personal hotspots with **~1–4 ms latency**, **native Android hardware cursor & keyboard (`/dev/uhid`)**, **zero video streaming**, and **no root required**.

---

## Why TabGlide?

Apple Universal Control and Samsung Multi Control don't interoperate, and virtual second-display apps stream compressed 60 fps video over Wi-Fi—resulting in artifacts, jitter, and lag.

TabGlide sends only tiny raw binary HID input frames (5–9 bytes per event over `TCP_NODELAY`) and creates a **real kernel-level virtual mouse and keyboard** on Android via `/dev/uhid`:

- **Native Android / One UI / Samsung DeX cursor** (smooth scrolling, right-click, drag-and-drop, hover, works in password fields & lock screen).
- **Zero video overhead** — feels virtually wired over 5 GHz Wi-Fi or personal hotspots.
- **Survives flaky Wi-Fi & hotspot switches** — ADB is only used **once per tablet reboot** to push and launch a tiny static ARM64 daemon (`tabglide-agent`). After that, the daemon runs independently across Home Wi-Fi, Mac Internet Sharing, Tablet hotspot, and phone personal hotspots.

---

## Architecture

```
┌──────────────────────────────────────────┐          Local Wi-Fi / Hotspot / USB          ┌────────────────────────────────────────┐
│            macOS Menu-Bar App            │                                               │       Android Tablet (No Root)         │
│         TabGlide.app (Swift/arm64)       │◄──── UDP :48291 (Beacon + Unicast Ping) ─────►│   /data/local/tmp/tabglide-agent       │
│                                          │                                               │          (Static Go/arm64)             │
│  • CGEventTap left-edge crossing         │───── TCP :48292 (TCP_NODELAY binary HID) ────►│  • /dev/uhid Virtual 5-btn Mouse       │
│  • Cursor hide/lock + virtual boundary   │◄──── 500 ms Ping/Pong Heartbeat ──────────────│  • /dev/uhid Virtual Boot Keyboard     │
│  • 4-layer Wi-Fi/Hotspot auto-discovery  │                                               │  • Auto-resets keys/buttons on drop    │
│  • Auto-ADB bootstrapper (USB + mDNS)    │                                               │  • Survives ADB disconnect & roaming   │
└──────────────────────────────────────────┘                                               └────────────────────────────────────────┘
```

### 4-Layer Auto-Discovery (Wi-Fi & Hotspots)

| Network Topology | How TabGlide Finds Your Tablet Automatically |
| --- | --- |
| **Home / Office 5 GHz Wi-Fi** | Multi-interface UDP broadcast beacon + unicast ping/reply (`< 1s`) |
| **Tablet Personal Hotspot** | Probes macOS default gateway IP directly (`netstat -rn`) |
| **Mac Personal Hotspot (`bridge100`)** | Scans macOS ARP neighbor table (`arp -an`) |
| **Phone Personal Hotspot (e.g., Honor)** | UDP beacon + ARP + fast parallel `/24` TCP sweep (~1.4 s, works even when broadcasts are filtered) |
| **USB-C Cable Fallback** | Automatic `adb forward tcp:48292 tcp:48292` over `127.0.0.1` |
| **Switching Networks** | `NWPathMonitor` triggers instant rediscovery when Wi-Fi/hotspot changes |

---

## Prerequisites

- **macOS 13+** on Apple Silicon (`swiftc` from Xcode Command Line Tools)
- **Go 1.22+** (to cross-compile the static `linux/arm64` Android agent)
- **ADB** (`brew install android-platform-tools`)
- **Android 11+ tablet** with **Developer options** enabled (USB Debugging or Wireless Debugging)

---

## Build & Run

```bash
git clone git@github.com:mshroom15/tabglide.git
cd tabglide

# Run Go protocol & UHID struct layout tests
make test

# Build & install self-contained TabGlide.app (with custom icon + embedded agent) to /Applications
make install

# Launch TabGlide from /Applications (or via Spotlight)
open /Applications/TabGlide.app
```

> **Tip:** Opening **TabGlide** from `/Applications` or Spotlight while it's already running in the menu bar opens the **Control Center** window (with live latency, sensitivity/scroll sliders, Launch at Login, Wireless Debugging pairing, and connection logs).

---

## First-Time Setup

### 1. Grant macOS Accessibility Permission
On first launch, macOS will prompt for **Accessibility** access (needed for `CGEventTap` to detect the left screen edge and intercept input while controlling the tablet):
- **System Settings → Privacy & Security → Accessibility → Enable TabGlide**

### 2. Start the Agent on Your Tablet (once per tablet reboot)

Choose either method:

- **Option A — Wireless Debugging (no cable):**
  1. On your tablet: **Settings → Developer options → Wireless debugging → ON**.
  2. Tap **Pair device with pairing code**.
  3. Click the **TabGlide menu bar icon → Connection & Wireless ADB → Pair Wireless Debugging…**
  4. Enter the Pairing `IP:Port` and 6-digit code, then click **Pair & Start Agent**.
  5. Once started, you can freely switch Wi-Fi networks or hotspots — TabGlide reconnects automatically without needing Wireless ADB again until the tablet reboots.

- **Option B — 2-Second USB-C Bootstrap:**
  1. Enable **USB debugging** on your tablet.
  2. Plug USB-C into your Mac for 2 seconds — TabGlide automatically pushes and starts `tabglide-agent`, grabs the tablet's Wi-Fi IP, and keeps running wirelessly once you unplug.

---

## Controls & Shortcuts

No Android app (APK) is needed — TabGlide pushes a tiny standalone daemon via ADB once per reboot and swaps control between your Mac and tablet cleanly via a global keyboard shortcut (no flaky edge-sliding or cursor drift).

| Action | Control |
| --- | --- |
| **Swap Mac ↔ Tablet** *(Default)* | `⌥\`` (`Option + Backtick`) |
| **Alternative Swap Shortcuts** *(selectable in menu bar)* | `Double-Tap Right ⌥`, `⌃⌥Tab`, `Double-Tap Right ⌘`, `⌥Space` |
| **Emergency Return to Mac** | `⌃⌥Esc` (`Control + Option + Esc`) |
| **Paste Mac Clipboard to Tablet** | `⌃⌥V` (`Control + Option + V`) — types clipboard text via UHID keyboard |
| **Smart Mac Shortcuts** *(default ON)* | `Cmd + C/V/X/Z/A/T/W/L` → `Ctrl + ...` on Android; `Ctrl + H` Home, `Ctrl + Tab` Recents, `Ctrl + Backspace` Back |

### Samsung DeX Tip
TabGlide works identically in both **normal One UI mode** and **Samsung DeX**. Samsung doesn't expose an ADB shell command to toggle standalone tablet DeX directly, so you can toggle DeX anytime from the tablet's Quick Settings panel (or set up a **Samsung Modes & Routines** rule to launch DeX automatically when a physical keyboard is connected).

---

## Safety Guarantees

- **Zero stuck cursor:** All network writes run asynchronously off the `CGEventTap` thread (so Wi-Fi hiccups never stall macOS input), a 750 ms watchdog verifies tap state and connection health, and Mac cursor position is saved & restored cleanly on return.
- **No stuck keys or buttons:** Returning to Mac or losing connection immediately sends an all-keys-up and all-buttons-up HID report on the tablet.
- **Clean exit:** macOS sleep, screen lock, `Quit`, `SIGINT`, and `SIGTERM` all unconditionally restore cursor visibility and association.

---

## Project Structure

```
TabGlide/
├── Makefile
├── scripts/build.sh             # Cross-compiles agent + builds & ad-hoc signs TabGlide.app
├── agent/                       # Static Go linux/arm64 daemon pushed to /data/local/tmp/
│   ├── main.go                  # TCP server, screen size/orientation query, lifecycle
│   ├── uhid.go                  # /dev/uhid virtual mouse + boot keyboard + ASCII typer
│   ├── discovery.go             # Multi-interface UDP broadcaster + unicast responder
│   ├── protocol.go              # Binary wire protocol
│   ├── daemon_linux.go          # setsid daemonizer (survives ADB disconnect)
│   └── protocol_test.go         # Unit tests for UHID ABI struct & wire framing
└── macos/                       # Native Swift macOS menu-bar host app
    ├── Info.plist
    └── Sources/
        ├── main.swift
        ├── AppDelegate.swift    # Menu bar UI, Wireless ADB pairing modal, HUD pill
        ├── InputController.swift# CGEventTap edge crossing, smooth scroll, HID key map
        ├── NetworkManager.swift # 4-layer auto-discovery, NWPathMonitor, TCP_NODELAY, heartbeat
        ├── ADBManager.swift     # USB + Wireless ADB mDNS auto-bootstrapper
        ├── Protocol.swift       # Binary wire encoder + macOS CGKeyCode → USB HID table
        └── Settings.swift       # UserDefaults preferences
```

---

## Troubleshooting

- **Cursor won't cross the left edge:** Check that TabGlide shows `● Connected` in the menu bar and is enabled in **System Settings → Privacy & Security → Accessibility**. (If you rebuilt `TabGlide.app`, remove and re-add TabGlide in Accessibility because ad-hoc signatures change.)
- **Tablet not found after reboot:** Re-enable Wireless Debugging (or plug USB-C for 2 seconds) and click **Connection & Wireless ADB → Auto-Start Agent via ADB**.
- **Check agent logs on the tablet:**
  ```bash
  adb shell cat /data/local/tmp/tabglide-agent.log
  ```

---

## License

MIT — see [LICENSE](LICENSE).
