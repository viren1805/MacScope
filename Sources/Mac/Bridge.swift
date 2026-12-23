import SwiftUI
import Foundation
import AppKit
import Network
import Security

final class Bridge: ObservableObject {
    @Published var pairingKey = ""
    @Published var status = "Starting"
    @Published var clients = 0
    @Published var latest: Snapshot?
    @Published var sensorEnabled = false
    private let queue = DispatchQueue(label: "MacScope.network")
    private var listener: NWListener?
    private var peers: [UUID: SecureStream] = [:]
    private let metrics = Metrics()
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
        prepareFolders()
        secret = loadSecret()
        pairingKey = hex(secret)
        sensorEnabled = sensorPath != nil
        listen()
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.tick() }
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
            listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
            self.listener = listener
            listener.start(queue: queue)
        } catch { status = error.localizedDescription }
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
    private func tick() {
        var snap = metrics.sample()
        snap.temperature = sensorTemperature
        snap.approvals = readFiles(Approval.self, from: requestFolder)
        snap.usage = readFiles(Usage.self, from: usageFolder).filter { Date().timeIntervalSince($0.updated) < 86400 }
        latest = snap
        queue.async { [weak self] in
            guard let self else { return }
            for peer in self.peers.values where peer.authenticated { peer.send(Message("snapshot", snapshot: snap)) }
        }
        if let path = sensorPath { sampleSensor(path) }
    }
    private var sensorBusy = false
    private func sampleSensor(_ path: String) {
        guard !sensorBusy else { return }
        sensorBusy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let p = Process(); let pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: path); p.arguments = ["pipe", "-s", "1", "-n", "1"]
            p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
            var temp: Double?
            if (try? p.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   let temps = obj["temp"] as? [String: Any] {
                    temp = temps["cpu_temp_avg"] as? Double
                }
            }
            DispatchQueue.main.async {
                self?.sensorBusy = false
                self?.sensorTemperature = temp
            }
        }
    }
    private var sensorTemperature: Double?
    private func readFiles<T: Decodable>(_ type: T.Type, from dir: URL) -> [T] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap {
            guard let data = try? Data(contentsOf: $0), data.count < 65536 else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
    }
    private func handle(_ command: Command, stream: SecureStream?) {
        var reply = "Action unavailable"
        if command.kind == "forceQuit", let pid = command.pid, let bundle = command.bundle,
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
