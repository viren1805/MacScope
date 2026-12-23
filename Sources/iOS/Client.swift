import SwiftUI
import Network
import Security

final class ScopeClient: ObservableObject {
    @Published var snapshot: Snapshot = .demo
    @Published var demo = true
    @Published var connected = false
    @Published var status = "Preview mode"
    @Published var hosts: [NWBrowser.Result] = []
    @Published var history: [Double] = Snapshot.demoHistory
    @Published var notice = ""
    private let queue = DispatchQueue(label: "MacScope.client")
    private var browser: NWBrowser?
    private var stream: SecureStream?
    private var generation = UUID()
    func browse() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: "_macscope._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            DispatchQueue.main.async { self?.hosts = Array(results).sorted { Self.name($0) < Self.name($1) } }
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { DispatchQueue.main.async { self?.status = error.localizedDescription } }
        }
        browser = b; b.start(queue: queue)
    }
    static func name(_ result: NWBrowser.Result) -> String {
        if case let .service(name, _, _, _) = result.endpoint { return name }
        return String(describing: result.endpoint)
    }
    func connect(_ host: NWBrowser.Result, key: String) {
        guard let secret = unhex(key) else { status = "Enter the 64-character pairing key."; return }
        saveKey(key)
        let token = UUID(); generation = token
        status = "Connecting…"
        queue.async { [weak self] in
            guard let self else { return }
            self.stream?.close()
            let s = SecureStream(NWConnection(to: host.endpoint, using: .tcp), secret: secret, server: false, queue: self.queue)
            self.stream = s
            s.onMessage = { [weak self] message in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    if let snap = message.snapshot {
                        if self.demo { self.history = [] }
                        self.snapshot = snap; self.demo = false; self.connected = true; self.status = "Encrypted link"
                        self.history.append(snap.cpu)
                        if self.history.count > 60 { self.history.removeFirst() }
                    }
                    if let text = message.text { self.show(text) }
                }
            }
            s.onClose = { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    self.connected = false; self.status = "Disconnected · check key and network"
                }
            }
            s.start()
        }
    }
    func send(_ command: Command) {
        if demo {
            if command.kind == "forceQuit" || command.kind == "quit" {
                snapshot.processes.removeAll { $0.pid == command.pid }
            } else if command.kind == "decision" {
                snapshot.approvals.removeAll { $0.id == command.requestID }
            }
            show("Preview action completed")
            return
        }
        guard connected else { show("Reconnect to your Mac first"); return }
        queue.async { [weak self] in self?.stream?.send(Message("command", command: command)) }
    }
    func preview() {
        generation = UUID()
        queue.async { [weak self] in self?.stream?.close(); self?.stream = nil }
        demo = true; connected = false; status = "Preview mode"; snapshot = .demo; history = Snapshot.demoHistory
    }
    func show(_ message: String) {
        notice = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.notice == message { self?.notice = "" }
        }
    }
    func savedKey() -> String {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "MacScope.Pairing", kSecAttrAccount as String: "host", kSecReturnData as String: true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let d = result as? Data else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
    private func saveKey(_ key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "MacScope.Pairing", kSecAttrAccount as String: "host"]
        let data = Data(key.utf8)
        if SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary) != errSecSuccess {
            var add = q; add[kSecValueData as String] = data; _ = SecItemAdd(add as CFDictionary, nil)
        }
    }
}

extension Snapshot {
    static let demoHistory: [Double] = {
        var values: [Double] = []
        for i in 0..<60 {
            let wave = 13.0 * sin(Double(i) * 0.51)
            let ripple = 8.0 * cos(Double(i) * 1.31)
            let value = 31.0 + wave + ripple + Double(i % 11)
            values.append(max(6.0, min(82.0, value)))
        }
        return values
    }()
    static var demo: Snapshot {
        Snapshot(host: "Studio Mac", cpu: 38, memoryUsed: 19_300_000_000, memoryTotal: 34_360_000_000,
                 thermal: "Nominal", temperature: 52.4, uptime: 172800, cores: 12,
                 processes: [
                    AppProcess(pid: 101, name: "Visual Studio Code", bundle: "com.microsoft.VSCode", cpu: 21.8, memoryMB: 1240),
                    AppProcess(pid: 102, name: "ChatGPT", bundle: "com.openai.chat", cpu: 12.4, memoryMB: 810),
                    AppProcess(pid: 103, name: "Safari", bundle: "com.apple.Safari", cpu: 7.2, memoryMB: 960),
                    AppProcess(pid: 104, name: "Claude", bundle: "com.anthropic.claudefordesktop", cpu: 3.1, memoryMB: 440)
                 ],
                 approvals: [Approval(id: "00000000-0000-0000-0000-000000000001", provider: "Claude Code", title: "Run terminal command", detail: "swift test", created: Date())],
                 usage: [Usage(provider: "Codex", window: "5 hour", percent: 36, resets: nil, updated: Date()),
                         Usage(provider: "Claude", window: "Weekly", percent: 58, resets: nil, updated: Date())], timestamp: Date())
    }
}
