import SwiftUI
import Foundation
import AppKit
import Network
import Security

final class Bridge: ObservableObject {
    private struct ClaudeReport: Decodable { var updated: Double; var hasLimits: Bool }
    @Published var pairingKey = ""
    @Published var status = "Starting"
    @Published var clients = 0
    @Published var latest: Snapshot?
    @Published var sensorEnabled = false
    private let queue = DispatchQueue(label: "MacScope.network")
    private var listener: NWListener?
    private var remoteListener: NWListener?
    @Published var remoteIP = UserDefaults.standard.string(forKey: "MacScope.remoteIP") ?? ""
    @Published private(set) var remoteEnabled = false
    @Published private(set) var remoteStatus = "Remote access off"
    private var peers: [UUID: SecureStream] = [:]
    private let metrics = Metrics()
    private let sensors = SensorReader()
    private let codexReader = CodexUsageReader()
    private let claudeSetup = ClaudeUsageSetup()
    let agents = AgentController()
    @Published var claudeConfigured = false
    @Published var claudeMessage = ""
    private var codexUsage: [Usage] = []
    @Published var codexStatus = "Waiting for Codex"
    @Published var codexUsageEnabled = UserDefaults.standard.object(forKey: "MacScope.codexUsage") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(codexUsageEnabled, forKey: "MacScope.codexUsage")
            if codexUsageEnabled {
                codexReader.reset(); codexStatus = "Waiting for Codex"
            } else {
                codexUsage = []; codexStatus = "Disabled"
            }
        }
    }
    private var sensorHardware: Hardware?
    private var sensorTemperature: Double?
    private var lastSensorReading = Date.distantPast
    @Published var sensorStatus = "Waiting for sensors"
    private var timer: Timer?
    private var secret = Data()
    private let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MacScope", isDirectory: true)
    private var requestFolder: URL { folder.appendingPathComponent("Requests", isDirectory: true) }
    private var usageFolder: URL { folder.appendingPathComponent("Usage", isDirectory: true) }
    private var sensorPath: String? {
        ["/opt/homebrew/bin/macmon", "/usr/local/bin/macmon"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    private func prepareFolders() {
        for dir in [folder, requestFolder, usageFolder] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }
    func start() {
        guard timer == nil else { return }
        agents.onUpdate = { [weak self] in self?.broadcastWorkspace() }
        agents.prepareRunner()
        prepareFolders()
        claudeConfigured = claudeSetup.isEnabled()
        if claudeConfigured {
            do { try claudeSetup.refreshInstalledScript() }
            catch { claudeMessage = error.localizedDescription }
        }
        secret = loadSecret()
        pairingKey = hex(secret)
        sensorEnabled = sensorPath != nil
        sensors.onReading = { [weak self] data in
            guard let self, let (hardware, temperature) = decodeSensor(data) else { return }
            self.sensorHardware = hardware
            self.sensorTemperature = temperature
            self.lastSensorReading = Date()
            self.sensorStatus = "macmon live"
        }
        sensors.onStatus = { [weak self] status in self?.sensorStatus = status }
        sensors.ensureRunning()
        listen()
        if UserDefaults.standard.bool(forKey: "MacScope.remoteEnabled") { enableRemote() }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
    }
    var hasClaudeUsage: Bool { latest?.usage.contains(where: { $0.provider == "Claude" }) ?? false }
    func configureClaude(enabled: Bool) {
        do {
            if enabled { try claudeSetup.enable() } else { try claudeSetup.disable() }
            claudeConfigured = claudeSetup.isEnabled()
            claudeMessage = enabled ? "Run Claude Code and send a message to receive usage." : "Previous status line restored."
        } catch {
            claudeConfigured = claudeSetup.isEnabled()
            claudeMessage = error.localizedDescription
        }
    }
    private func loadSecret() -> Data {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "MacScope.Pairing", kSecAttrAccount as String: "local"]
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        if SecItemCopyMatching(read as CFDictionary, &item) == errSecSuccess, let data = item as? Data, data.count == 32 { return data }
        let data = randomBytes(32)
        var add = query
        add[kSecValueData as String] = data
        _ = SecItemAdd(add as CFDictionary, nil)
        return data
    }
    func rotateKey() {
        let data = randomBytes(32)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "MacScope.Pairing", kSecAttrAccount as String: "local"]
        let update: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) != errSecSuccess {
            var add = query; add[kSecValueData as String] = data
            _ = SecItemAdd(add as CFDictionary, nil)
        }
        secret = data; pairingKey = hex(data)
        queue.async { [weak self] in
            guard let self else { return }
            for peer in self.peers.values { peer.close() }
            self.peers.removeAll()
        }
    }
    private func listen() {
        do {
            let listener = try NWListener(using: .tcp, on: .any)
            listener.service = NWListener.Service(name: Host.current().localizedName ?? "Mac", type: "_macscope._tcp")
            listener.stateUpdateHandler = { [weak self] state in
                DispatchQueue.main.async {
                    switch state {
                    case .ready: self?.status = "Discoverable"
                    case .failed(let error): self?.status = "Network error: \(error.localizedDescription)"
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard !Self.isTailnetPeer(connection) else { connection.cancel(); return }
                self?.accept(connection)
            }
            self.listener = listener
            listener.start(queue: queue)
        } catch { status = error.localizedDescription }
    }
    func enableRemote() {
        let ip = remoteIP.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isTailnetIPv4(ip) else { remoteStatus = "Enter your Mac’s Tailscale IPv4 address."; return }
        remoteListener?.cancel(); remoteListener = nil
        do {
            // Network.framework cannot reliably bind a listener to the Tailscale
            // virtual interface via requiredLocalEndpoint. Filter peers on accept.
            let remote = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: macScopeRemotePort)!)
            remote.newConnectionHandler = { [weak self] connection in
                guard Self.isTailnetPeer(connection) else { connection.cancel(); return }
                self?.accept(connection)
            }
            remote.stateUpdateHandler = { [weak self, weak remote] state in
                DispatchQueue.main.async {
                    guard let self, self.remoteListener === remote else { return }
                    switch state {
                    case .ready:
                        self.remoteEnabled = true; self.remoteIP = ip
                        self.remoteStatus = "Listening on \(ip):\(macScopeRemotePort)"
                        UserDefaults.standard.set(ip, forKey: "MacScope.remoteIP")
                        UserDefaults.standard.set(true, forKey: "MacScope.remoteEnabled")
                    case .failed(let error):
                        self.remoteEnabled = false; self.remoteStatus = "Remote connection failed: \(error.localizedDescription)"
                        self.remoteListener = nil
                    default: break
                    }
                }
            }
            remoteListener = remote; remoteStatus = "Starting remote listener…"
            remote.start(queue: queue)
        } catch { remoteEnabled = false; remoteStatus = error.localizedDescription }
    }
    func disableRemote() {
        remoteListener?.cancel(); remoteListener = nil
        remoteEnabled = false; remoteStatus = "Remote access off"
        UserDefaults.standard.set(false, forKey: "MacScope.remoteEnabled")
        // Existing authenticated streams must also be revoked.
        queue.async { [weak self] in
            guard let self else { return }
            for peer in self.peers.values { peer.close() }
            self.peers.removeAll()
        }
    }
    private static func isTailnetPeer(_ connection: NWConnection) -> Bool {
        guard case let .hostPort(host, _) = connection.endpoint,
              case let .ipv4(address) = host else { return false }
        return isTailnetIPv4(String(describing: address))
    }
    private func accept(_ connection: NWConnection) {
        guard peers.count < 8 else { connection.cancel(); return }
        let id = UUID()
        let stream = SecureStream(connection, secret: secret, server: true, queue: queue)
        peers[id] = stream
        stream.onClose = { [weak self] in self?.peers.removeValue(forKey: id); self?.updateClients() }
        stream.onMessage = { [weak self, weak stream] message in
            guard let self else { return }
            self.updateClients()
            if message.kind == "hello" {
                DispatchQueue.main.async {
                    guard let snapshot = self.latest else { return }
                    self.queue.async { stream?.send(Message("snapshot", snapshot: snapshot)) }
                }
            } else if message.kind == "command", let command = message.command {
                DispatchQueue.main.async { self.handle(command, stream: stream) }
            }
        }
        stream.start()
    }
    private func updateClients() {
        let count = peers.values.filter { $0.authenticated }.count
        DispatchQueue.main.async { [weak self] in self?.clients = count }
    }
    private func broadcastWorkspace() {
        let workspace = agents.snapshot
        queue.async { [weak self] in
            guard let self else { return }
            for peer in self.peers.values where peer.authenticated {
                peer.send(Message("workspace", workspace: workspace))
            }
        }
    }
    private func tick() {
        var snap = metrics.sample()
        agents.refresh()
        snap.agentWorkspace = agents.snapshot
        sensors.ensureRunning()
        var base = snap.hardware ?? Hardware()
        if Date().timeIntervalSince(lastSensorReading) < 10, var hardware = sensorHardware {
            hardware.coreLoads = base.coreLoads
            hardware.chip = base.chip; hardware.os = base.os
            hardware.diskTotal = hardware.diskTotal ?? base.diskTotal
            hardware.diskUsed = hardware.diskUsed ?? base.diskUsed
            hardware.swapUsed = hardware.swapUsed ?? base.swapUsed
            hardware.swapTotal = hardware.swapTotal ?? base.swapTotal
            hardware.memoryPressure = hardware.memoryPressure ?? base.memoryPressure
            base = hardware
            snap.temperature = sensorTemperature
            if let used = hardware.ramUsed, let total = hardware.ramTotal, total > 0, used <= total {
                snap.memoryUsed = used; snap.memoryTotal = total
            }
        } else {
            base.sensorStatus = sensorStatus == "macmon live" ? "Sensor data stale" : sensorStatus
        }
        snap.hardware = base
        snap.approvals = readFiles(Approval.self, from: requestFolder)
        if codexUsageEnabled {
            codexReader.refresh { [weak self] usage, status in
                guard let self, self.codexUsageEnabled else { return }
                self.codexUsage = usage; self.codexStatus = status
            }
        }
        let now = Date()
        let reported = readFiles(Usage.self, from: usageFolder).filter {
            let age = now.timeIntervalSince($0.updated)
            return age >= 0 && age < 86400 && ($0.resets == nil || $0.resets! > now)
        }
        snap.claudeConfigured = claudeConfigured
        let report = (try? Data(contentsOf: usageFolder.appendingPathComponent("claude-status.json")))
            .flatMap { try? JSONDecoder().decode(ClaudeReport.self, from: $0) }
        if !claudeConfigured { snap.claudeState = "disabled" }
        else if reported.contains(where: { $0.provider == "Claude" }) { snap.claudeState = "live" }
        else if let report, Date().timeIntervalSince1970 - report.updated < 86400, !report.hasLimits {
            snap.claudeState = "noLimits"
        } else { snap.claudeState = "waiting" }
        snap.usage = Dictionary(grouping: reported, by: \.id).values
            .compactMap { $0.max(by: { $0.updated < $1.updated }) }
            .sorted { $0.id < $1.id }
        if codexUsageEnabled {
            snap.usage += codexUsage.filter { Date().timeIntervalSince($0.updated) < 600 }
        }
        latest = snap
        queue.async { [weak self] in
            guard let self else { return }
            for peer in self.peers.values where peer.authenticated { peer.send(Message("snapshot", snapshot: snap)) }
        }
    }
    private func readFiles<T: Decodable>(_ type: T.Type, from dir: URL) -> [T] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap {
            guard let data = try? Data(contentsOf: $0), data.count < 65536 else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
    }
    private func handle(_ command: Command, stream: SecureStream?) {
        var reply = "Action unavailable"
        if command.kind == "startCodex", let prompt = command.prompt {
            reply = agents.startTask(prompt)
            broadcastWorkspace()
        } else if command.kind == "stopCodex" {
            reply = agents.stopTask()
        } else if command.kind == "forceQuit", let pid = command.pid, let bundle = command.bundle,
           let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
           pid != ProcessInfo.processInfo.processIdentifier, (app.bundleIdentifier ?? "") == bundle {
            reply = app.forceTerminate() ? "Force quit requested" : "Could not force quit app"
        } else if command.kind == "quit", let pid = command.pid, let bundle = command.bundle,
                  let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular,
                  pid != ProcessInfo.processInfo.processIdentifier, (app.bundleIdentifier ?? "") == bundle {
            reply = app.terminate() ? "Quit requested" : "Could not quit app"
        } else if command.kind == "decision", let id = command.requestID, let allow = command.allow,
                  UUID(uuidString: id) != nil {
            let request = requestFolder.appendingPathComponent(id + ".json")
            let decision = requestFolder.appendingPathComponent(id + ".decision")
            if FileManager.default.fileExists(atPath: request.path), !FileManager.default.fileExists(atPath: decision.path),
               let data = try? JSONSerialization.data(withJSONObject: ["allow": allow]),
               (try? data.write(to: decision, options: .atomic)) != nil {
                reply = allow ? "Approval sent" : "Denial sent"
            }
        }
        queue.async { stream?.send(Message("result", text: reply)) }
    }
}
