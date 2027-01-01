import Foundation
import Network
import Darwin

struct TabletInfo {
    var deviceName: String
    var host: String
    var port: UInt16
    var screenW: Int
    var screenH: Int
    var isTunnel: Bool
}

enum ConnectionState {
    case searching(String)
    case connected(TabletInfo, rttMs: Double)
}

final class NetworkManager {
    static let shared = NetworkManager()

    var onStateChange: ((ConnectionState) -> Void)?
    var onDisconnected: (() -> Void)?
    var onTabletScreenUpdate: ((Int, Int) -> Void)?

    // Dedicated non-blocking TX queue so CGEventTap NEVER blocks on socket I/O!
    private let txQueue = DispatchQueue(label: "tabglide.net.tx", qos: .userInteractive)
    private let discQueue = DispatchQueue(label: "tabglide.net.discovery", qos: .utility)

    private var tcpFD: Int32 = -1
    private var udpFD: Int32 = -1
    private var running = false
    private var connected = false
    private var connecting = false

    private var currentTablet: TabletInfo?
    private var pingSeq: UInt32 = 0
    private var pendingPingSentAt: [UInt32: CFAbsoluteTime] = [:]
    private var lastPongAt: CFAbsoluteTime = 0
    private var lastRTTMs: Double = 0
    private var lastSubnetSweepAt: CFAbsoluteTime = 0
    private var lastADBCheckAt: CFAbsoluteTime = 0
    private var adbForwardAvailable = false

    private var pathMonitor: NWPathMonitor?
    private let stateLock = NSLock()
    private var logEntries: [String] = []

    private init() {}

    var isConnected: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return connected
    }

    var recentLogs: [String] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return logEntries
    }

    private func addLog(_ msg: String) {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        let line = "[\(fmt.string(from: Date()))] \(msg)"
        stateLock.lock()
        logEntries.append(line)
        if logEntries.count > 25 {
            logEntries.removeFirst(logEntries.count - 25)
        }
        stateLock.unlock()
    }

    func start() {
        guard !running else { return }
        running = true
        addLog("TabGlide network engine started")
        notifyState(.searching("Scanning Wi-Fi & Hotspots…"))
        setupUDPListener()
        setupPathMonitor()
        startDiscoveryLoop()
        startHeartbeatLoop()
        triggerADBBootstrap(forceRestart: false)
    }

    func stop() {
        running = false
        pathMonitor?.cancel()
        pathMonitor = nil
        disconnect(reason: "Stopped")
        if udpFD >= 0 {
            close(udpFD)
            udpFD = -1
        }
    }

    func triggerImmediateRescan() {
        discQueue.async {
            self.addLog("Manual rescan triggered")
            self.lastSubnetSweepAt = 0
            self.lastADBCheckAt = 0
            self.sendDiscoveryPings(includeSubnetUnicast: true)
            self.tryDirectCandidates()
        }
    }

    func connectDirect(host: String, port: UInt16 = WireProtocol.controlPort) {
        discQueue.async {
            if self.isConnected {
                self.disconnect(reason: "Switching host…")
            }
            self.addLog("Connecting directly to \(host):\(port)")
            _ = self.attemptConnect(host: host, port: port, isTunnel: host == "127.0.0.1")
        }
    }

    func triggerADBBootstrap(forceRestart: Bool = false) {
        ADBManager.shared.autoBootstrap(forceRestart: forceRestart) { [weak self] res in
            guard let self = self else { return }
            self.discQueue.async {
                self.adbForwardAvailable = res.adbForwardReady
                self.addLog("ADB: \(res.message)")
                if res.success {
                    for ip in res.candidateIPs {
                        AppSettings.shared.rememberIP(ip)
                    }
                    if !self.isConnected {
                        // Prefer direct Wi-Fi IP first (lowest latency & survives ADB disconnect)
                        for ip in res.candidateIPs {
                            if self.attemptConnect(host: ip, port: WireProtocol.controlPort, isTunnel: false) {
                                return
                            }
                        }
                        // Fallback to `adb forward` over 127.0.0.1 (works even on AP-isolated hotspots & USB!)
                        if res.adbForwardReady {
                            _ = self.attemptConnect(host: "127.0.0.1", port: WireProtocol.controlPort, isTunnel: true)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 100% Non-Blocking Input Transmission (NEVER stalls CGEventTap!)

    func send(_ data: Data) {
        stateLock.lock()
        let ok = connected
        stateLock.unlock()
        guard ok else { return }

        txQueue.async { [weak self] in
            self?.sendOnTXQueue(data)
        }
    }

    private func sendOnTXQueue(_ data: Data) {
        stateLock.lock()
        let fd = tcpFD
        let ok = connected
        stateLock.unlock()
        guard ok, fd >= 0 else { return }

        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalSent = 0
            let count = data.count
            while totalSent < count {
                let n = Darwin.send(fd, base.advanced(by: totalSent), count - totalSent, 0)
                if n <= 0 {
                    if errno == EINTR { continue }
                    self.disconnect(reason: "Write failed (errno \(errno))")
                    return
                }
                totalSent += n
            }
        }
    }

    // MARK: - Network Path Monitor (Instant recovery on Wi-Fi / Hotspot switch)

    private func setupPathMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] _ in
            guard let self = self, self.running else { return }
            self.discQueue.async {
                self.addLog("Network interface changed — rescanning")
                self.lastSubnetSweepAt = 0
                if !self.isConnected {
                    self.notifyState(.searching("Network changed — reconnecting…"))
                    self.sendDiscoveryPings(includeSubnetUnicast: true)
                    self.tryDirectCandidates()
                }
            }
        }
        monitor.start(queue: discQueue)
        self.pathMonitor = monitor
    }

    // MARK: - Layer 1: UDP Beacon Listener + Broadcast & Unicast Ping

    private func setupUDPListener() {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = WireProtocol.discoveryPort.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)

        let bindOK = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        guard bindOK else {
            addLog("UDP :\(WireProtocol.discoveryPort) bind failed")
            close(fd)
            return
        }
        self.udpFD = fd

        DispatchQueue(label: "tabglide.net.udp.rx", qos: .utility).async { [weak self] in
            var buf = [UInt8](repeating: 0, count: 512)
            while let self = self, self.running {
                var src = sockaddr_in()
                var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &src) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(fd, &buf, buf.count, 0, $0, &srcLen)
                    }
                }
                if n <= 0 {
                    if !self.running { break }
                    usleep(100_000)
                    continue
                }
                guard let msg = String(bytes: buf[0..<n], encoding: .utf8) else { continue }
                if msg.hasPrefix(WireProtocol.discoveryMagicAgent + "|") {
                    var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    var inAddr = src.sin_addr
                    inet_ntop(AF_INET, &inAddr, &ipBuf, socklen_t(INET_ADDRSTRLEN))
                    let senderIP = String(cString: ipBuf)
                    let parts = msg.split(separator: "|").map(String.init)
                    let port = (parts.count >= 3 ? UInt16(parts[2]) : nil) ?? WireProtocol.controlPort
                    if !senderIP.isEmpty && !self.isConnected {
                        self.addLog("UDP beacon received from \(senderIP):\(port)")
                        self.discQueue.async {
                            _ = self.attemptConnect(host: senderIP, port: port, isTunnel: false)
                        }
                    }
                }
            }
        }
    }

    private func sendUDPPing(to ip: String) {
        guard udpFD >= 0 else { return }
        let payload = Array(WireProtocol.discoveryMagicMac.utf8)
        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        dst.sin_port = WireProtocol.discoveryPort.bigEndian
        if inet_pton(AF_INET, ip, &dst.sin_addr) == 1 {
            _ = withUnsafePointer(to: &dst) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(udpFD, payload, payload.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    /// Sends UDP pings to broadcast addresses + unicast to all known IPs, gateways, ARP neighbors,
    /// AND optionally all 254 IPs of local private /24 subnets (unicast bypasses hotspot broadcast blocks!).
    private func sendDiscoveryPings(includeSubnetUnicast: Bool) {
        var targets = Set<String>()
        for b in localBroadcastAddresses() { targets.insert(b) }
        if !AppSettings.shared.manualIP.isEmpty { targets.insert(AppSettings.shared.manualIP) }
        for ip in AppSettings.shared.lastKnownIPs { targets.insert(ip) }
        for gw in queryDefaultGateways() { targets.insert(gw) }
        for arp in queryARPNeighbors() { targets.insert(arp) }

        if includeSubnetUnicast {
            for (prefix, selfOctet) in localPrivateSubnets() {
                for host in 1...254 where host != selfOctet {
                    targets.insert("\(prefix).\(host)")
                }
            }
        }

        for ip in targets {
            sendUDPPing(to: ip)
        }
    }

    // MARK: - Discovery Loop

    private func startDiscoveryLoop() {
        discQueue.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            self?.discoveryTick()
        }
    }

    private func discoveryTick() {
        guard running else { return }
        if !isConnected && !connecting {
            let now = CFAbsoluteTimeGetCurrent()
            let doSubnetPing = (now - lastSubnetSweepAt > 5.0)
            if doSubnetPing {
                lastSubnetSweepAt = now
            }

            // Fast non-invasive UDP ping (broadcast + unicast to candidates + periodic /24 unicast sweep)
            sendDiscoveryPings(includeSubnetUnicast: doSubnetPing)

            // Wait 300ms for any UDP beacon reply before trying direct TCP candidates
            discQueue.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self = self, self.running, !self.isConnected, !self.connecting else { return }
                self.tryDirectCandidates()
            }

            // Every 8s while disconnected, check ADB (USB or Wireless mDNS) to auto-start agent or tunnel
            if now - lastADBCheckAt > 8.0 {
                lastADBCheckAt = now
                triggerADBBootstrap(forceRestart: false)
            }
        }

        discQueue.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            self?.discoveryTick()
        }
    }

    /// Directly attempts real TabGlide TCP connections (no dummy probe-and-close churn!).
    private func tryDirectCandidates() {
        guard !isConnected, !connecting else { return }

        var candidates: [String] = []
        let manual = AppSettings.shared.manualIP
        if !manual.isEmpty { candidates.append(manual) }
        candidates.append(contentsOf: AppSettings.shared.lastKnownIPs)
        candidates.append(contentsOf: queryDefaultGateways())
        candidates.append(contentsOf: queryARPNeighbors())
        if adbForwardAvailable { candidates.append("127.0.0.1") }

        var unique: [String] = []
        var seen = Set<String>()
        for ip in candidates where !ip.isEmpty && !seen.contains(ip) {
            seen.insert(ip)
            unique.append(ip)
        }

        for ip in unique {
            if isConnected || !running { return }
            if attemptConnect(host: ip, port: WireProtocol.controlPort, isTunnel: ip == "127.0.0.1", connectTimeoutMs: 350) {
                return
            }
        }
    }

    // MARK: - TCP Connection & Read Loop

    @discardableResult
    private func attemptConnect(host: String, port: UInt16, isTunnel: Bool, connectTimeoutMs: Int32 = 700) -> Bool {
        stateLock.lock()
        if connected || connecting {
            stateLock.unlock()
            return false
        }
        connecting = true
        stateLock.unlock()

        defer {
            stateLock.lock()
            connecting = false
            stateLock.unlock()
        }

        let fd = openNonBlockingTCP(host: host, port: port, timeoutMs: connectTimeoutMs)
        guard fd >= 0 else { return false }

        var one: Int32 = 1
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        var tos: Int32 = IPTOS_LOWDELAY
        setsockopt(fd, IPPROTO_IP, IP_TOS, &tos, socklen_t(MemoryLayout<Int32>.size))

        // Short timeout on Hello handshake to confirm it's really TabGlide Agent
        var tv = timeval(tv_sec: 1, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        guard let hello = readHelloPacket(fd: fd, host: host, port: port, isTunnel: isTunnel) else {
            close(fd)
            return false
        }

        var noTimeout = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &noTimeout, socklen_t(MemoryLayout<timeval>.size))
        // Set a modest send timeout on TX queue so dead Wi-Fi sockets never hang TX indefinitely
        var sndTV = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &sndTV, socklen_t(MemoryLayout<timeval>.size))

        stateLock.lock()
        tcpFD = fd
        connected = true
        currentTablet = hello
        lastPongAt = CFAbsoluteTimeGetCurrent()
        pendingPingSentAt.removeAll()
        stateLock.unlock()

        if !isTunnel {
            AppSettings.shared.rememberIP(host)
        }

        addLog("Connected to \(hello.deviceName) via \(isTunnel ? "ADB tunnel" : host) (\(hello.screenW)×\(hello.screenH))")
        notifyState(.connected(hello, rttMs: 0))
        DispatchQueue.main.async {
            self.onTabletScreenUpdate?(hello.screenW, hello.screenH)
        }

        startReadLoop(fd: fd)
        return true
    }

    private func readExact(fd: Int32, count: Int) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = buf.withUnsafeMutableBytes { ptr in
                Darwin.recv(fd, ptr.baseAddress!.advanced(by: got), count - got, 0)
            }
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                return nil
            }
            got += n
        }
        return buf
    }

    private func readHelloPacket(fd: Int32, host: String, port: UInt16, isTunnel: Bool) -> TabletInfo? {
        guard let hdr = readExact(fd: fd, count: 6), hdr[0] == WireProtocol.msgHello else {
            return nil
        }
        let w = Int(UInt16(hdr[1]) << 8 | UInt16(hdr[2]))
        let h = Int(UInt16(hdr[3]) << 8 | UInt16(hdr[4]))
        let nameLen = Int(hdr[5])
        var name = "Android Tablet"
        if nameLen > 0, let nameBytes = readExact(fd: fd, count: nameLen), let decoded = String(bytes: nameBytes, encoding: .utf8) {
            name = decoded
        }
        return TabletInfo(deviceName: name, host: host, port: port, screenW: max(w, 800), screenH: max(h, 600), isTunnel: isTunnel)
    }

    private func startReadLoop(fd: Int32) {
        DispatchQueue(label: "tabglide.net.tcp.rx", qos: .userInteractive).async { [weak self] in
            while let self = self, self.running {
                guard let typeByte = self.readExact(fd: fd, count: 1)?.first else {
                    self.disconnect(reason: "Connection lost")
                    return
                }
                switch typeByte {
                case WireProtocol.msgPong:
                    guard let b = self.readExact(fd: fd, count: 4) else {
                        self.disconnect(reason: "Connection lost")
                        return
                    }
                    let seq = (UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3])
                    let now = CFAbsoluteTimeGetCurrent()
                    self.stateLock.lock()
                    self.lastPongAt = now
                    if let sent = self.pendingPingSentAt.removeValue(forKey: seq) {
                        self.lastRTTMs = max(0.1, (now - sent) * 1000.0)
                    }
                    let tablet = self.currentTablet
                    let rtt = self.lastRTTMs
                    self.stateLock.unlock()
                    if let t = tablet {
                        self.notifyState(.connected(t, rttMs: rtt))
                    }
                case WireProtocol.msgHello:
                    guard let hdr = self.readExact(fd: fd, count: 5) else {
                        self.disconnect(reason: "Connection lost")
                        return
                    }
                    let w = Int(UInt16(hdr[0]) << 8 | UInt16(hdr[1]))
                    let h = Int(UInt16(hdr[2]) << 8 | UInt16(hdr[3]))
                    let nameLen = Int(hdr[4])
                    var name = self.currentTablet?.deviceName ?? "Android Tablet"
                    if nameLen > 0, let nb = self.readExact(fd: fd, count: nameLen), let s = String(bytes: nb, encoding: .utf8) {
                        name = s
                    }
                    self.stateLock.lock()
                    if var t = self.currentTablet {
                        t.screenW = max(w, 800)
                        t.screenH = max(h, 600)
                        t.deviceName = name
                        self.currentTablet = t
                    }
                    self.stateLock.unlock()
                    DispatchQueue.main.async {
                        self.onTabletScreenUpdate?(max(w, 800), max(h, 600))
                    }
                default:
                    self.disconnect(reason: "Protocol desync")
                    return
                }
            }
        }
    }

    // MARK: - Heartbeat (1.0s ping, 6.0s timeout — tolerant of hotspot Wi-Fi powersave spikes)

    private func startHeartbeatLoop() {
        txQueue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.heartbeatTick()
        }
    }

    private func heartbeatTick() {
        guard running else { return }
        if isConnected {
            let now = CFAbsoluteTimeGetCurrent()
            stateLock.lock()
            let elapsedSincePong = now - lastPongAt
            pingSeq &+= 1
            let seq = pingSeq
            pendingPingSentAt[seq] = now
            if pendingPingSentAt.count > 16 {
                pendingPingSentAt = pendingPingSentAt.filter { now - $0.value < 8.0 }
            }
            stateLock.unlock()

            if elapsedSincePong > 6.0 {
                disconnect(reason: "Wi-Fi timeout — reconnecting…")
            } else {
                sendOnTXQueue(WireProtocol.encodePing(seq: seq))
            }
        }
        txQueue.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.heartbeatTick()
        }
    }

    private func disconnect(reason: String) {
        stateLock.lock()
        let wasConnected = connected
        let fd = tcpFD
        tcpFD = -1
        connected = false
        currentTablet = nil
        pendingPingSentAt.removeAll()
        stateLock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        if wasConnected {
            addLog("Disconnected: \(reason)")
            DispatchQueue.main.async {
                self.onDisconnected?()
            }
            notifyState(.searching(reason))
            triggerImmediateRescan()
        }
    }

    private func notifyState(_ state: ConnectionState) {
        DispatchQueue.main.async {
            self.onStateChange?(state)
        }
    }

    // MARK: - Socket & Interface Helpers

    private func openNonBlockingTCP(host: String, port: UInt16, timeoutMs: Int32) -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard fd >= 0 else { return -1 }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &addr.sin_addr) == 1 else {
            close(fd)
            return -1
        }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if res != 0 && errno != EINPROGRESS {
            close(fd)
            return -1
        }

        if res != 0 {
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let pr = poll(&pfd, 1, timeoutMs)
            if pr <= 0 {
                close(fd)
                return -1
            }
            var soErr: Int32 = 0
            var soLen = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen)
            if soErr != 0 {
                close(fd)
                return -1
            }
        }

        _ = fcntl(fd, F_SETFL, flags)
        return fd
    }

    private func localBroadcastAddresses() -> [String] {
        var result = Set<String>(["255.255.255.255"])
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return Array(result) }
        defer { freeifaddrs(first) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let flags = Int32(cur.pointee.ifa_flags)
            if (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
               let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
               let mask = cur.pointee.ifa_netmask {
                let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                let nm = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
                var bcast = in_addr(s_addr: ip | ~nm)
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &bcast, &buf, socklen_t(INET_ADDRSTRLEN))
                let s = String(cString: buf)
                if !s.isEmpty { result.insert(s) }
            }
            ptr = cur.pointee.ifa_next
        }
        return Array(result)
    }

    private func localPrivateSubnets() -> [(prefix: String, selfOctet: Int)] {
        var out: [(String, Int)] = []
        var seen = Set<String>()
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return out }
        defer { freeifaddrs(first) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let flags = Int32(cur.pointee.ifa_flags)
            let name = String(cString: cur.pointee.ifa_name)
            let isRelevant = name.hasPrefix("en") || name.hasPrefix("bridge") || name.hasPrefix("ap")
            if isRelevant, (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
               let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var sinAddr = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &sinAddr, &buf, socklen_t(INET_ADDRSTRLEN))
                let ipStr = String(cString: buf)
                let octets = ipStr.split(separator: ".").compactMap { Int($0) }
                if octets.count == 4 {
                    let isPrivate = (octets[0] == 192 && octets[1] == 168) ||
                                    (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) ||
                                    (octets[0] == 10)
                    if isPrivate {
                        let prefix = "\(octets[0]).\(octets[1]).\(octets[2])"
                        if !seen.contains(prefix) {
                            seen.insert(prefix)
                            out.append((prefix, octets[3]))
                        }
                    }
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return out
    }

    private func queryDefaultGateways() -> [String] {
        guard let output = runQuickShell("/usr/sbin/netstat", ["-rn", "-f", "inet"]) else { return [] }
        var gateways: [String] = []
        for line in output.split(separator: "\n") {
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            if cols.count >= 2, cols[0] == "default" {
                let gw = cols[1]
                if gw.split(separator: ".").count == 4 && !gateways.contains(gw) {
                    gateways.append(gw)
                }
            }
        }
        return gateways
    }

    private func queryARPNeighbors() -> [String] {
        guard let output = runQuickShell("/usr/sbin/arp", ["-an"]) else { return [] }
        var ips: [String] = []
        for line in output.split(separator: "\n") {
            let s = String(line)
            if s.contains("incomplete") { continue }
            guard let lParen = s.firstIndex(of: "("), let rParen = s.firstIndex(of: ")"), lParen < rParen else { continue }
            let ip = String(s[s.index(after: lParen)..<rParen])
            if ip.hasSuffix(".255") || ip.hasPrefix("224.") || ip.hasPrefix("239.") || ip.hasPrefix("169.254.") {
                continue
            }
            if ip.split(separator: ".").count == 4 && !ips.contains(ip) {
                ips.append(ip)
            }
        }
        return ips
    }

    private func runQuickShell(_ path: String, _ args: [String]) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do { try proc.run() } catch { return nil }
        proc.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)
    }
}
