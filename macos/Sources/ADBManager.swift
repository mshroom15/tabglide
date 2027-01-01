import Foundation

struct ADBBootstrapResult {
    let success: Bool
    let message: String
    let candidateIPs: [String]
    let adbForwardReady: Bool
}

final class ADBManager {
    static let shared = ADBManager()

    private let queue = DispatchQueue(label: "tabglide.adb", qos: .utility)
    private var isBootstrapping = false

    private init() {}

    func findADBPath() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "\(home)/Library/Android/sdk/platform-tools/adb",
            "/opt/homebrew/share/android-commandlinetools/platform-tools/adb"
        ]
        for p in candidates where FileManager.default.isExecutableFile(atPath: p) {
            return p
        }
        if let whichOut = runCommand("/usr/bin/which", ["adb"], timeout: 2.0)?.output {
            let trimmed = whichOut.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && FileManager.default.isExecutableFile(atPath: trimmed) {
                return trimmed
            }
        }
        return nil
    }

    func findAgentBinaryPath() -> String? {
        if let resURL = Bundle.main.resourceURL {
            let bundled = resURL.appendingPathComponent("tabglide-agent").path
            if FileManager.default.fileExists(atPath: bundled) {
                return bundled
            }
        }
        let exeDir = (Bundle.main.executablePath as NSString?)?.deletingLastPathComponent ?? ""
        let nearby = [
            (exeDir as NSString).appendingPathComponent("tabglide-agent"),
            (exeDir as NSString).appendingPathComponent("../Resources/tabglide-agent"),
            FileManager.default.currentDirectoryPath + "/build/tabglide-agent"
        ]
        for p in nearby where FileManager.default.fileExists(atPath: p) {
            return p
        }
        return nil
    }

    /// Discovers any USB or Wireless ADB devices (including Android 11+ mDNS _adb-tls-connect._tcp),
    /// pushes tabglide-agent if needed, starts it daemonized, extracts the tablet's Wi-Fi/hotspot IPs,
    /// AND configures `adb forward tcp:48292 tcp:48292` as a guaranteed fallback even on AP-isolated hotspots.
    func autoBootstrap(forceRestart: Bool = false, completion: @escaping (ADBBootstrapResult) -> Void) {
        queue.async {
            if self.isBootstrapping {
                completion(ADBBootstrapResult(success: false, message: "ADB scan already running", candidateIPs: [], adbForwardReady: false))
                return
            }
            self.isBootstrapping = true
            defer { self.isBootstrapping = false }

            guard let adb = self.findADBPath() else {
                completion(ADBBootstrapResult(success: false, message: "adb not found (brew install android-platform-tools)", candidateIPs: [], adbForwardReady: false))
                return
            }
            guard let agentBin = self.findAgentBinaryPath() else {
                completion(ADBBootstrapResult(success: false, message: "Embedded tabglide-agent binary not found", candidateIPs: [], adbForwardReady: false))
                return
            }

            // Step 1: Check currently attached devices first; only invoke mdns connect if none are ready
            var readySerials = self.listReadyDevices(adb: adb)
            if readySerials.isEmpty {
                if let mdns = self.runCommand(adb, ["mdns", "services"], timeout: 3.0) {
                    for line in mdns.output.split(separator: "\n") {
                        let s = String(line)
                        if s.contains("_adb-tls-connect._tcp") {
                            let parts = s.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
                            if let endpoint = parts.last, endpoint.contains(":") {
                                _ = self.runCommand(adb, ["connect", endpoint], timeout: 3.5)
                            }
                        }
                    }
                }
                readySerials = self.listReadyDevices(adb: adb)
            }

            guard let target = readySerials.first(where: { $0.isUSB }) ?? readySerials.first else {
                completion(ADBBootstrapResult(success: false, message: "No ADB device attached", candidateIPs: [], adbForwardReady: false))
                return
            }

            // Step 2: Check if tabglide-agent is already running
            var needsStart = forceRestart
            if !needsStart {
                let pidCheck = self.runCommand(adb, ["-s", target.serial, "shell", "pidof tabglide-agent"], timeout: 3.0)
                let pidStr = pidCheck?.output.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if pidStr.isEmpty {
                    needsStart = true
                }
            }

            if needsStart {
                let pushRes = self.runCommand(adb, ["-s", target.serial, "push", agentBin, "/data/local/tmp/tabglide-agent"], timeout: 12.0)
                if pushRes?.exitCode != 0 {
                    completion(ADBBootstrapResult(success: false, message: "adb push failed: \(pushRes?.output ?? "")", candidateIPs: [], adbForwardReady: false))
                    return
                }
                _ = self.runCommand(adb, ["-s", target.serial, "shell", "chmod 755 /data/local/tmp/tabglide-agent"], timeout: 3.0)
                let startRes = self.runCommand(adb, ["-s", target.serial, "shell", "/data/local/tmp/tabglide-agent --daemon"], timeout: 6.0)
                if startRes?.exitCode != 0 {
                    completion(ADBBootstrapResult(success: false, message: "Failed starting agent: \(startRes?.output ?? "")", candidateIPs: [], adbForwardReady: false))
                    return
                }
            }

            // Step 3: Set up `adb forward` on BOTH USB and Wireless ADB devices as a guaranteed tunnel fallback!
            let fwd = self.runCommand(adb, ["-s", target.serial, "forward", "tcp:\(WireProtocol.controlPort)", "tcp:\(WireProtocol.controlPort)"], timeout: 3.0)
            let adbForwardReady = (fwd?.exitCode == 0)

            // Step 4: Extract all tablet LAN/Wi-Fi/Hotspot IPv4 addresses directly from the tablet!
            var ips: [String] = []
            if let ipOut = self.runCommand(adb, ["-s", target.serial, "shell", "ip -4 -o addr show"], timeout: 3.0) {
                for line in ipOut.output.split(separator: "\n") {
                    let s = String(line)
                    if s.contains(" lo ") || s.contains(" rmnet") || s.contains(" ccmni") || s.contains(" dummy") {
                        continue
                    }
                    if let range = s.range(of: #"inet\s+(\d+\.\d+\.\d+\.\d+)"#, options: .regularExpression) {
                        let match = String(s[range]).replacingOccurrences(of: "inet", with: "").trimmingCharacters(in: .whitespaces)
                        if !match.hasPrefix("127.") && !ips.contains(match) {
                            ips.append(match)
                        }
                    }
                }
            }

            if target.serial.contains(":") {
                let hostPart = String(target.serial.split(separator: ":").first ?? "")
                if hostPart.split(separator: ".").count == 4 && !ips.contains(hostPart) {
                    ips.insert(hostPart, at: 0)
                }
            }

            completion(ADBBootstrapResult(
                success: true,
                message: "Agent active on \(target.serial) (\(ips.joined(separator: ", ")))",
                candidateIPs: ips,
                adbForwardReady: adbForwardReady
            ))
        }
    }

    func pairAndBootstrap(pairEndpoint: String, pairingCode: String, connectEndpoint: String?, completion: @escaping (ADBBootstrapResult) -> Void) {
        queue.async {
            guard let adb = self.findADBPath() else {
                completion(ADBBootstrapResult(success: false, message: "adb not found", candidateIPs: [], adbForwardReady: false))
                return
            }

            let trimmedPair = pairEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedCode = pairingCode.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedPair.isEmpty && !trimmedCode.isEmpty {
                let pairRes = self.runCommand(adb, ["pair", trimmedPair, trimmedCode], timeout: 10.0)
                guard let pairRes = pairRes, pairRes.exitCode == 0 else {
                    completion(ADBBootstrapResult(success: false, message: "Pairing failed: \(pairRes?.output ?? "timeout")", candidateIPs: [], adbForwardReady: false))
                    return
                }
            }

            if let conn = connectEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines), !conn.isEmpty {
                let connRes = self.runCommand(adb, ["connect", conn], timeout: 6.0)
                if connRes?.exitCode != 0 {
                    completion(ADBBootstrapResult(success: false, message: "adb connect failed: \(connRes?.output ?? "timeout")", candidateIPs: [], adbForwardReady: false))
                    return
                }
            }

            self.autoBootstrap(forceRestart: true, completion: completion)
        }
    }

    func disableWirelessDebugging(completion: @escaping (Bool, String) -> Void) {
        queue.async {
            guard let adb = self.findADBPath() else {
                completion(false, "adb not found")
                return
            }
            let ready = self.listReadyDevices(adb: adb)
            guard let target = ready.first else {
                completion(false, "No ADB device currently connected")
                return
            }
            let res = self.runCommand(adb, ["-s", target.serial, "shell", "settings put global adb_wifi_enabled 0"], timeout: 4.0)
            if res?.exitCode == 0 {
                completion(true, "Wireless Debugging turned OFF — tabglide-agent stays running!")
            } else {
                completion(false, "Could not toggle setting: \(res?.output ?? "timeout")")
            }
        }
    }

    private func listReadyDevices(adb: String) -> [(serial: String, isUSB: Bool)] {
        guard let devOut = runCommand(adb, ["devices", "-l"], timeout: 3.0) else { return [] }
        var list: [(serial: String, isUSB: Bool)] = []
        for rawLine in devOut.output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("List of devices") { continue }
            let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard cols.count >= 2, cols[1] == "device" else { continue }
            let serial = cols[0]
            let isUSB = !serial.contains(":") && !serial.contains("_adb-tls-connect")
            list.append((serial, isUSB))
        }
        return list
    }

    private func runCommand(_ launchPath: String, _ args: [String], timeout: TimeInterval) -> (exitCode: Int32, output: String)? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: launchPath)
        proc.arguments = args
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        do {
            try proc.run()
        } catch {
            return nil
        }

        let sem = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in sem.signal() }
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            proc.terminate()
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let str = String(data: data, encoding: .utf8) ?? ""
        return (proc.terminationStatus, str)
    }
}
