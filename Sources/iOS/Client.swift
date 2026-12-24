import SwiftUI
import Network
import Security
import UserNotifications
import WidgetKit

final class ScopeClient: ObservableObject {
    @Published var snapshot = Snapshot.empty
    @Published var connected = false
    @Published var connecting = false
    @Published var status = "Not connected"
    @Published var hosts: [NWBrowser.Result] = []
    @Published var history: [Double] = []
    @Published var notice = ""
    @Published var pendingPrompt: String?
    @Published var screenFrame: ScreenFrame?
    @Published var screenError = ""
    @Published var projectReply: ProjectReply?
    @Published var alertsEnabled = UserDefaults.standard.bool(forKey: "MacScope.taskAlerts")
    private var taskStatuses: [String: String] = [:]
    private var lastWidgetUpdate = Date.distantPast
    var screenViewing = false
    private let queue = DispatchQueue(label: "MacScope.client")
    private var browser: NWBrowser?
    private var stream: SecureStream?
    private var generation = UUID()
    private var attemptedAutoConnect = false
    private var reconnectEnabled = false
    private var retryCount = 0

    func browse() {
        guard browser == nil else { return }
        if let ip = UserDefaults.standard.string(forKey: "MacScope.remoteHost"), isTailnetIPv4(ip), !savedKey().isEmpty {
            attemptedAutoConnect = true
            connectRemote(ip, key: savedKey(), automatic: true)
        }
        let b = NWBrowser(for: .bonjour(type: "_macscope._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.hosts = Array(results).sorted { Self.name($0) < Self.name($1) }
                if !self.attemptedAutoConnect, !self.connected, !self.connecting,
                   let name = UserDefaults.standard.string(forKey: "MacScope.lastHost"),
                   let host = self.hosts.first(where: { Self.name($0) == name }),
                   !self.savedKey().isEmpty {
                    self.attemptedAutoConnect = true
                    self.connect(host, key: self.savedKey(), automatic: true)
                }
            }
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
    func connect(_ host: NWBrowser.Result, key: String, automatic: Bool = false) {
        connect(endpoint: host.endpoint, name: Self.name(host), remote: nil, key: key, automatic: automatic)
    }
    func connectRemote(_ ip: String, key: String, automatic: Bool = false) {
        let ip = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isTailnetIPv4(ip) else { status = "Enter the Mac’s Tailscale IPv4 address."; return }
        connect(endpoint: .hostPort(host: NWEndpoint.Host(ip), port: NWEndpoint.Port(rawValue: macScopeRemotePort)!),
                name: ip, remote: ip, key: key, automatic: automatic)
    }
    private func connect(endpoint: NWEndpoint, name hostName: String, remote: String?, key: String, automatic: Bool) {
        guard let secret = unhex(key) else { status = "Enter the 64-character pairing key."; return }
        if !automatic { reconnectEnabled = false; retryCount = 0 }
        else { reconnectEnabled = true }
        let token = UUID(); generation = token
        connecting = true; connected = false; history = []; snapshot = .empty
        status = "Connecting…"
        queue.async { [weak self] in
            guard let self else { return }
            self.stream?.close()
            let s = SecureStream(NWConnection(to: endpoint, using: .tcp), secret: secret, server: false, queue: self.queue)
            self.stream = s
            s.onMessage = { [weak self] message in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    if message.kind == "screen" {
                        guard self.screenViewing else { return }
                        self.screenFrame = message.screen
                        self.screenError = message.text ?? ""
                        return
                    }
                    if let workspace = message.workspace {
                        self.snapshot.agentWorkspace = workspace
                        self.observeTasks(workspace.tasks)
                        if let prompt = self.pendingPrompt, workspace.tasks?.first?.prompt == prompt {
                            self.pendingPrompt = nil
                        }
                    }
                    if let project = message.project { self.projectReply = project }
                    if let snap = message.snapshot {
                        if !self.connected {
                            self.reconnectEnabled = true
                            self.retryCount = 0
                            self.saveKey(key)
                            UserDefaults.standard.set(hostName, forKey: "MacScope.lastHost")
                            if let remote { UserDefaults.standard.set(remote, forKey: "MacScope.remoteHost") }
                            else { UserDefaults.standard.removeObject(forKey: "MacScope.remoteHost") }
                        }
                        self.snapshot = snap; self.connected = true; self.connecting = false
                        self.observeTasks(snap.agentWorkspace?.tasks)
                        self.updateWidget(snap)
                        self.status = "Encrypted link"
                        self.history.append(snap.cpu)
                        if self.history.count > 90 { self.history.removeFirst() }
                    }
                    if let text = message.text {
                        if self.pendingPrompt != nil { self.pendingPrompt = nil }
                        self.show(text)
                    }
                }
            }
            s.onClose = { [weak self] in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    self.connected = false; self.connecting = false
                    self.snapshot = .empty; self.history = []
                    self.screenFrame = nil
                    self.status = "Disconnected · check network and pairing key"
                    if self.reconnectEnabled { self.scheduleReconnect(token) }
                }
            }
            s.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, weak s] in
                guard let self, self.generation == token, self.connecting else { return }
                self.queue.async { s?.close() }
            }
        }
    }
    private func scheduleReconnect(_ token: UUID) {
        guard retryCount < 3 else { reconnectEnabled = false; return }
        status = "Disconnected · retrying"
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.generation == token, self.reconnectEnabled, !self.connected, !self.connecting else { return }
            let name = UserDefaults.standard.string(forKey: "MacScope.lastHost")
            if let ip = UserDefaults.standard.string(forKey: "MacScope.remoteHost"), isTailnetIPv4(ip) {
                self.retryCount += 1
                self.connectRemote(ip, key: self.savedKey(), automatic: true)
                return
            }
            guard let host = self.hosts.first(where: { Self.name($0) == name }) else {
                self.scheduleReconnect(token); return
            }
            self.retryCount += 1
            self.connect(host, key: self.savedKey(), automatic: true)
        }
    }
    func send(_ command: Command) {
        guard connected else { show("Connect to your Mac first"); return }
        if command.kind == "startCodex" || command.kind == "startClaude" { pendingPrompt = command.prompt }
        queue.async { [weak self] in self?.stream?.send(Message("command", command: command)) }
    }
    func disconnect() {
        pendingPrompt = nil
        screenFrame = nil; screenError = ""
        generation = UUID(); attemptedAutoConnect = true; reconnectEnabled = false
        queue.async { [weak self] in self?.stream?.close(); self?.stream = nil }
        connected = false; connecting = false; status = "Disconnected"
        snapshot = .empty; history = []
        projectReply = nil; taskStatuses = [:]
        UserDefaults(suiteName: "group.dev.macscope.shared")?.removeObject(forKey: "reading")
        WidgetCenter.shared.reloadAllTimelines()
        UserDefaults.standard.removeObject(forKey: "MacScope.lastHost")
        UserDefaults.standard.removeObject(forKey: "MacScope.remoteHost")
    }
    func setTaskAlerts(_ enabled: Bool) {
        guard enabled else {
            alertsEnabled = false; UserDefaults.standard.set(false, forKey: "MacScope.taskAlerts"); return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            DispatchQueue.main.async {
                self?.alertsEnabled = granted
                UserDefaults.standard.set(granted, forKey: "MacScope.taskAlerts")
                if !granted { self?.show("Enable notifications in iPhone Settings.") }
            }
        }
    }
    private func observeTasks(_ tasks: [PhoneTask]?) {
        guard let tasks else { return }
        for task in tasks {
            if alertsEnabled, taskStatuses[task.id] == "Running",
               ["Completed", "Failed", "Interrupted"].contains(task.status) {
                let content = UNMutableNotificationContent()
                content.title = "\(task.provider ?? "Codex") task \(task.status.lowercased())"
                content.body = task.prompt
                content.sound = .default
                UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: task.id, content: content, trigger: nil))
                show(content.title)
            }
            taskStatuses[task.id] = task.status
        }
    }
    private func updateWidget(_ snap: Snapshot) {
        guard Date().timeIntervalSince(lastWidgetUpdate) > 60,
              let shared = UserDefaults(suiteName: "group.dev.macscope.shared") else { return }
        lastWidgetUpdate = Date()
        var reading: [String: Any] = ["host": snap.host, "cpu": snap.cpu, "memoryUsed": NSNumber(value: snap.memoryUsed),
            "memoryTotal": NSNumber(value: snap.memoryTotal), "updated": snap.timestamp]
        if let temperature = snap.temperature { reading["temperature"] = temperature }
        shared.set(reading, forKey: "reading")
        WidgetCenter.shared.reloadAllTimelines()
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
    static var empty: Snapshot {
        Snapshot(host: "No Mac connected", cpu: 0, memoryUsed: 0, memoryTotal: 0,
                 thermal: "Unavailable", temperature: nil, uptime: 0, cores: 0,
                 processes: [], approvals: [], usage: [], timestamp: .distantPast)
    }
}
