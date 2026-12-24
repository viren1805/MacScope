import SwiftUI
import Foundation
import AppKit
import Network
import Security
import ScreenCaptureKit
import ApplicationServices

private enum ProjectTools {
    private static func git(_ root: URL, _ arguments: [String]) -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["--literal-pathspecs", "-C", root.path, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"] + arguments
        process.standardOutput = pipe; process.standardError = pipe
        do { try process.run() } catch { return "Git could not start: " + error.localizedDescription }
        var output = Data()
        while true {
            let chunk = pipe.fileHandleForReading.readData(ofLength: 16384)
            if chunk.isEmpty { break }
            if output.count < 60000 { output.append(chunk.prefix(60000 - output.count)) }
        }
        process.waitUntilExit()
        return String(decoding: output, as: UTF8.self)
    }
    private static func resolve(_ path: String, root: URL) -> URL? {
        let parts = path.split(separator: "/").map(String.init)
        guard !path.hasPrefix("/"), parts.allSatisfy({ !$0.hasPrefix(".") }) else { return nil }
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        let candidate = parts.reduce(base) { $0.appendingPathComponent($1) }.standardizedFileURL.resolvingSymlinksInPath()
        guard candidate.path == base.path || candidate.path.hasPrefix(base.path + "/") else { return nil }
        let relative = String(candidate.path.dropFirst(base.path.count))
        guard relative.split(separator: "/").allSatisfy({ !$0.hasPrefix(".") }) else { return nil }
        return candidate
    }
    static func handle(_ command: Command, root: String) -> ProjectReply {
        let path = command.path ?? ""
        let base = URL(fileURLWithPath: root, isDirectory: true)
        var reply = ProjectReply(kind: command.kind, path: path, text: "")
        if command.kind == "projectGit" {
            guard !path.hasPrefix("/"), path.split(separator: "/").allSatisfy({ $0 != ".." && $0 != ".git" }) else {
                reply.text = "Invalid repository path."; return reply
            }
        }
        guard let url = command.kind == "projectGit" ? base : resolve(path, root: base) else {
            reply.text = "Invalid project path."; return reply
        }
        if command.kind == "projectGit" {
            let top = git(base, ["rev-parse", "--show-toplevel"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard URL(fileURLWithPath: top).resolvingSymlinksInPath().path == base.resolvingSymlinksInPath().path else {
                reply.text = "Choose the root of a Git repository on the Mac."; return reply
            }
            reply.text = "BRANCH\n" + git(base, ["branch", "--show-current"])
                + "\nCHANGES\n" + git(base, ["status", "--short"])
                + "\nRECENT COMMITS\n" + git(base, ["log", "-8", "--format=%h %s"])
            if path.isEmpty {
                let records = git(base, ["status", "--porcelain=v1", "-z", "--no-renames"]).split(separator: "\0")
                reply.entries = records.compactMap { record in
                    guard record.count > 3 else { return nil }
                    let name = String(record.dropFirst(3))
                    return ProjectEntry(path: name, name: String(record.prefix(2)) + "  " + name, directory: false, size: 0)
                }
            }
            if !path.isEmpty {
                reply.text = "STAGED\n" + git(base, ["diff", "--cached", "--no-ext-diff", "--no-textconv", "--", path])
                    + "\nWORKING TREE\n" + git(base, ["diff", "--no-ext-diff", "--no-textconv", "--", path])
            }
        } else if command.kind == "projectFiles" {
            do {
                let urls = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles])
                reply.entries = urls.prefix(300).compactMap { item in
                    guard let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey]),
                          values.isSymbolicLink != true else { return nil }
                    let relative = path.isEmpty ? item.lastPathComponent : path + "/" + item.lastPathComponent
                    return ProjectEntry(path: relative, name: item.lastPathComponent, directory: values.isDirectory == true, size: Int64(values.fileSize ?? 0))
                }.sorted { $0.directory == $1.directory ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.directory }
            } catch { reply.text = error.localizedDescription }
        } else if command.kind == "projectWrite" {
            guard !path.isEmpty, let data = command.fileData, data.count <= 500000 else {
                reply.text = "Invalid upload. Maximum size is 500 KB."; return reply
            }
            do {
                try data.write(to: url, options: .withoutOverwriting)
                reply.text = "File uploaded."
            } catch { reply.text = "Upload failed: " + error.localizedDescription }
        } else {
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= 500000 else {
                    reply.text = "Only files up to 500 KB can be downloaded."; return reply
                }
                reply.data = try Data(contentsOf: url)
            } catch { reply.text = error.localizedDescription }
        }
        return reply
    }
}

final class Bridge: ObservableObject {
    private struct ClaudeReport: Decodable { var updated: Double; var hasLimits: Bool }
    @Published var pairingKey = ""
    @Published var status = "Starting"
    @Published var clients = 0
    @Published var latest: Snapshot?
    @Published var sensorEnabled = false
    @Published private(set) var screenSharing = false
    @Published private(set) var screenControl = false
    @Published private(set) var screenStatus = "Screen sharing off"
    @Published private(set) var siriEnabled = false
    @Published private(set) var siriStatus = "Siri access off"
    @Published var projectToolsEnabled = UserDefaults.standard.bool(forKey: "MacScope.projectTools") {
        didSet { UserDefaults.standard.set(projectToolsEnabled, forKey: "MacScope.projectTools") }
    }
    private var screenCapturing = false
    private var screenGeneration = UUID()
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
        snap.screenAccess = ScreenAccess(sharing: screenSharing, control: screenControl, status: screenStatus)
        snap.siriAccess = SiriAccess(enabled: siriEnabled, status: siriStatus)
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
        if ["projectGit", "projectFiles", "projectRead", "projectWrite"].contains(command.kind) {
            guard projectToolsEnabled, let root = agents.project else {
                var message = Message("project")
                message.project = ProjectReply(kind: command.kind, path: command.path ?? "", text: "Enable project tools and choose a folder on the Mac.")
                queue.async { stream?.send(message) }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let reply = ProjectTools.handle(command, root: root)
                var message = Message("project"); message.project = reply
                self?.queue.async { stream?.send(message) }
            }
            return
        }
        if command.kind == "endScreen" {
            setScreenSharing(false)
            queue.async { stream?.send(Message("result", text: "Screen sharing ended.")) }
            return
        }
        if command.kind == "openSiri" {
            openSiri { [weak self] reply in
                self?.queue.async { stream?.send(Message("result", text: reply)) }
            }
            return
        }
        if command.kind == "screenFrame" {
            captureScreen(stream: stream); return
        }
        if command.kind == "screenInput", let input = command.screenInput {
            if screenSharing && screenControl && AXIsProcessTrusted() { performScreenInput(input) }
            return
        }
        var reply = "Action unavailable"
        if command.kind == "startCodex", let prompt = command.prompt {
            reply = agents.startTask(prompt)
            broadcastWorkspace()
        } else if command.kind == "startClaude", let prompt = command.prompt {
            reply = agents.startClaudeTask(prompt)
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
    func setSiriAccess(_ enabled: Bool) {
        guard enabled else { siriEnabled = false; siriStatus = "Siri access off"; return }
        guard siriApplication() != nil else {
            siriEnabled = false
            siriStatus = "Siri was not found on this Mac."
            return
        }
        siriEnabled = true
        siriStatus = "Ready · Open Siri"
    }
    private func siriApplication() -> URL? {
        // Prefer the Siri AI app when installed. Older macOS versions use the Siri launcher.
        let candidates = [
            ("/System/Applications/Siri AI.app", "com.apple.campo"),
            ("/System/Applications/Siri.app", "com.apple.siri.launcher"),
            ("/System/Library/CoreServices/Siri.app", "com.apple.Siri")
        ]
        for (path, identifier) in candidates {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if Bundle(url: url)?.bundleIdentifier == identifier { return url }
        }
        return nil
    }
    private func openSiri(completion: @escaping (String) -> Void) {
        guard siriEnabled else { completion("Enable Siri access in MacScopeHost first."); return }
        guard let url = siriApplication() else { completion("Siri was not found on this Mac."); return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
            DispatchQueue.main.async {
                if let error {
                    completion("Could not open Siri: \(error.localizedDescription)")
                } else {
                    completion("Siri opened on your Mac.")
                }
            }
        }
    }
    func setScreenSharing(_ enabled: Bool) {
        screenGeneration = UUID()
        guard enabled else {
            screenSharing = false; screenControl = false; screenStatus = "Screen sharing off"; return
        }
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            screenStatus = "Grant Screen Recording access in System Settings, then enable sharing again."
            return
        }
        screenSharing = true; screenStatus = "Sharing main display"
    }
    func setScreenControl(_ enabled: Bool) {
        guard enabled else {
            screenControl = false
            if screenSharing { screenStatus = "Sharing main display" }
            return
        }
        guard screenSharing else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            screenStatus = "Grant Accessibility access, then enable control again."; return
        }
        screenControl = true; screenStatus = "Sharing main display · control enabled"
    }
    private func captureScreen(stream: SecureStream?) {
        guard screenSharing else { sendScreen(nil, error: screenStatus, stream: stream); return }
        guard CGPreflightScreenCaptureAccess() else {
            setScreenSharing(false); screenStatus = "Screen Recording permission is unavailable."
            sendScreen(nil, error: screenStatus, stream: stream); return
        }
        guard !screenCapturing else { return }
        screenCapturing = true
        let generation = screenGeneration
        Task { @MainActor in
            defer { self.screenCapturing = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                    self.sendScreen(nil, error: "Main display unavailable.", stream: stream); return
                }
                let config = SCStreamConfiguration()
                let scale = min(1.0, 1280.0 / Double(max(1, display.width)))
                config.width = max(1, Int(Double(display.width) * scale))
                config.height = max(1, Int(Double(display.height) * scale))
                config.showsCursor = true
                let image = try await SCScreenshotManager.captureImage(
                    contentFilter: SCContentFilter(display: display, excludingWindows: []), configuration: config)
                guard self.screenSharing, self.screenGeneration == generation else { return }
                let rep = NSBitmapImageRep(cgImage: image)
                var jpeg: Data?
                for quality in [0.65, 0.45, 0.25] {
                    jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
                    if let jpeg, jpeg.count < 550_000 { break }
                }
                guard let jpeg, jpeg.count < 550_000 else {
                    self.sendScreen(nil, error: "Screen frame too large.", stream: stream); return
                }
                self.sendScreen(ScreenFrame(jpeg: jpeg, width: image.width, height: image.height), error: nil, stream: stream)
            } catch {
                if self.screenSharing { self.sendScreen(nil, error: error.localizedDescription, stream: stream) }
            }
        }
    }
    private func sendScreen(_ frame: ScreenFrame?, error: String?, stream: SecureStream?) {
        queue.async { stream?.send(Message("screen", text: error, screen: frame)) }
    }
    private func performScreenInput(_ input: ScreenInput) {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        func point(_ x: Double?, _ y: Double?) -> CGPoint? {
            guard let x, let y, x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else { return nil }
            return CGPoint(x: bounds.minX + x * max(0, bounds.width - 1), y: bounds.minY + y * max(0, bounds.height - 1))
        }
        func mouse(_ type: CGEventType, _ p: CGPoint, _ button: CGMouseButton = .left) {
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button)?.post(tap: .cghidEventTap)
        }
        switch input.action {
        case "click", "rightClick":
            guard let p = point(input.x, input.y) else { return }
            if input.action == "click" { mouse(.leftMouseDown, p); mouse(.leftMouseUp, p) }
            else { mouse(.rightMouseDown, p, .right); mouse(.rightMouseUp, p, .right) }
        case "drag":
            guard let a = point(input.x, input.y), let b = point(input.endX, input.endY) else { return }
            mouse(.leftMouseDown, a)
            for i in 1...12 {
                let t = CGFloat(i) / 12
                mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
            mouse(.leftMouseUp, b)
        case "scroll":
            guard let p = point(input.x, input.y) else { return }
            mouse(.mouseMoved, p)
            let delta: Int32 = input.key == "up" ? 240 : -240
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)?.post(tap: .cghidEventTap)
        case "key":
            let shortcuts: [String: CGKeyCode] = ["copy": 8, "paste": 9, "selectAll": 0, "save": 1, "undo": 6]
            if let key = input.key, let code = shortcuts[key] {
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
                    event?.flags = .maskCommand
                    event?.post(tap: .cghidEventTap)
                }
                return
            }
            let keys: [String: CGKeyCode] = ["return": 36, "delete": 51, "escape": 53, "tab": 48,
                                             "left": 123, "right": 124, "down": 125, "up": 126]
            guard let key = input.key, let code = keys[key] else { return }
            CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)?.post(tap: .cghidEventTap)
            CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)?.post(tap: .cghidEventTap)
        case "text":
            guard let text = input.text, text.utf8.count <= 2000 else { return }
            for character in text {
                let units = Array(String(character).utf16)
                for down in [true, false] {
                    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
                    units.withUnsafeBufferPointer { event.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress!) }
                    event.post(tap: .cghidEventTap)
                }
            }
        default: break
        }
    }
}
