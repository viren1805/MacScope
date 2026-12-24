import Foundation
import CryptoKit
import Network
import Security
import Darwin

// Tailscale's default IPv4 allocation is 100.64.0.0/10.
func isTailnetIPv4(_ address: String) -> Bool {
    var raw = in_addr()
    guard inet_pton(AF_INET, address, &raw) == 1 else { return false }
    let value = UInt32(bigEndian: raw.s_addr)
    return value & 0xFFC00000 == 0x64400000
}
let macScopeRemotePort: UInt16 = 47831

struct AppProcess: Codable, Identifiable, Hashable {
    var id: Int32 { pid }
    var pid: Int32
    var name: String
    var bundle: String
    var cpu: Double
    var memoryMB: Double
}
struct Approval: Codable, Identifiable, Hashable {
    var id: String
    var provider: String
    var title: String
    var detail: String
    var created: Date
}
struct Usage: Codable, Identifiable, Hashable {
    var id: String { provider + ":" + window }
    var provider: String
    var window: String
    var percent: Double
    var resets: Date?
    var updated: Date
}
struct ProcessSample: Codable, Identifiable {
    var id: Int32 { pid }
    var pid: Int32
    var name: String
    var cpu: Double
    var memoryMB: Double
}
struct CoreTier: Codable, Identifiable {
    var id: String { label }
    var label: String
    var frequencyMHz: Double?
    var activePercent: Double?
}
struct Hardware: Codable {
    var coreLoads: [Double] = []
    var tiers: [CoreTier] = []
    var chip: String?
    var os: String?
    var ramUsed: UInt64?
    var ramTotal: UInt64?
    var memoryPressure: String?
    var pressurePercent: Double?
    var swapUsed: UInt64?
    var swapTotal: UInt64?
    var diskUsed: UInt64?
    var diskTotal: UInt64?
    var diskRead: Double?
    var diskWrite: Double?
    var networkIn: Double?
    var networkOut: Double?
    var gpuPercent: Double?
    var gpuFrequency: Double?
    var gpuTemperature: Double?
    var cpuPower: Double?
    var gpuPower: Double?
    var neuralPower: Double?
    var systemPower: Double?
    var fanRPM: [Double] = []
    var batteryPercent: Double?
    var batteryCharging: Bool?
    var batteryPlugged: Bool?
    var batteryCycles: Int?
    var sensorStatus: String?
}
struct Snapshot: Codable {
    var host: String
    var cpu: Double
    var memoryUsed: UInt64
    var memoryTotal: UInt64
    var thermal: String
    var temperature: Double?
    var uptime: Double
    var cores: Int
    var processes: [AppProcess]
    var approvals: [Approval]
    var usage: [Usage]
    var timestamp: Date
    var hardware: Hardware? = nil
    var allProcesses: [ProcessSample]? = nil
    var claudeConfigured: Bool? = nil
    var claudeState: String? = nil
    var agentWorkspace: AgentWorkspace? = nil
    var screenAccess: ScreenAccess? = nil
    var siriAccess: SiriAccess? = nil
}
struct SiriAccess: Codable {
    var enabled: Bool
    var status: String
}
struct ScreenAccess: Codable {
    var sharing: Bool
    var control: Bool
    var status: String
}
struct ScreenFrame: Codable {
    var jpeg: Data
    var width: Int
    var height: Int
}
struct ScreenInput: Codable {
    var action: String
    var x: Double? = nil
    var y: Double? = nil
    var endX: Double? = nil
    var endY: Double? = nil
    var text: String? = nil
    var key: String? = nil
}
struct AgentActivity: Codable, Identifiable {
    var id: String
    var provider: String
    var project: String
    var summary: String
    var updated: Date
}
struct AgentWorkspace: Codable {
    var activityEnabled: Bool
    var project: String?
    var tasksEnabled: Bool
    var activity: [AgentActivity]
    var task: AgentActivity?
    var running: Bool
    var tasks: [PhoneTask]? = nil
    var claudeTasksEnabled: Bool? = nil
}
struct PhoneTask: Codable, Identifiable {
    var id: String
    var prompt: String
    var project: String
    var status: String
    var result: String
    var created: Date
    var updated: Date
    var provider: String? = nil
}
struct ProjectEntry: Codable, Identifiable {
    var id: String { path }
    var path: String
    var name: String
    var directory: Bool
    var size: Int64
}
struct ProjectReply: Codable {
    var kind: String
    var path: String
    var text: String
    var entries: [ProjectEntry]? = nil
    var data: Data? = nil
}
struct Command: Codable {
    var kind: String
    var pid: Int32?
    var bundle: String?
    var requestID: String?
    var allow: Bool?
    var prompt: String? = nil
    var screenInput: ScreenInput? = nil
    var path: String? = nil
    var provider: String? = nil
    var fileData: Data? = nil
    init(_ kind: String, pid: Int32? = nil, bundle: String? = nil, requestID: String? = nil, allow: Bool? = nil) {
        self.kind = kind; self.pid = pid; self.bundle = bundle; self.requestID = requestID; self.allow = allow
    }
}
struct Message: Codable {
    var kind: String
    var snapshot: Snapshot?
    var command: Command?
    var text: String?
    var workspace: AgentWorkspace?
    var screen: ScreenFrame?
    var project: ProjectReply? = nil
    init(_ kind: String, snapshot: Snapshot? = nil, command: Command? = nil, text: String? = nil, workspace: AgentWorkspace? = nil, screen: ScreenFrame? = nil) {
        self.kind = kind; self.snapshot = snapshot; self.command = command; self.text = text; self.workspace = workspace
        self.screen = screen
    }
}
private struct Envelope: Codable { var sequence: UInt64; var message: Message }

func randomBytes(_ count: Int) -> Data {
    var bytes = [UInt8](repeating: 0, count: count)
    precondition(SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess)
    return Data(bytes)
}
func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
func unhex(_ string: String) -> Data? {
    let s = Array(string.filter { !$0.isWhitespace && $0 != "-" })
    guard s.count == 64 else { return nil }
    var data = Data()
    for i in stride(from: 0, to: s.count, by: 2) {
        guard let n = UInt8(String(s[i...i+1]), radix: 16) else { return nil }
        data.append(n)
    }
    return data
}

// A length-prefixed stream. Each connection uses fresh keys and strictly increasing counters.
final class SecureStream {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let secret: Data
    private let server: Bool
    private var buffer = Data()
    private var challenge = Data()
    private var sendKey: SymmetricKey?
    private var receiveKey: SymmetricKey?
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private(set) var authenticated = false
    var onMessage: ((Message) -> Void)?
    var onClose: (() -> Void)?
    init(_ connection: NWConnection, secret: Data, server: Bool, queue: DispatchQueue) {
        self.connection = connection; self.secret = secret; self.server = server; self.queue = queue
    }
    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if self.server {
                    self.challenge = randomBytes(32)
                    self.deriveKeys()
                    self.frame(self.challenge)
                }
                self.read()
            case .failed, .cancelled: self.onClose?()
            default: break
            }
        }
        connection.start(queue: queue)
    }
    private func deriveKeys() {
        let root = SymmetricKey(data: secret)
        let c2m = HKDF<SHA256>.deriveKey(inputKeyMaterial: root, salt: challenge, info: Data("MacScope c2m v1".utf8), outputByteCount: 32)
        let m2c = HKDF<SHA256>.deriveKey(inputKeyMaterial: root, salt: challenge, info: Data("MacScope m2c v1".utf8), outputByteCount: 32)
        sendKey = server ? m2c : c2m
        receiveKey = server ? c2m : m2c
    }
    private func frame(_ payload: Data) {
        var size = UInt32(payload.count).bigEndian
        var packet = Data(bytes: &size, count: 4)
        packet.append(payload)
        connection.send(content: packet, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.close() }
        })
    }
    func send(_ message: Message) {
        guard let key = sendKey,
              let data = try? JSONEncoder().encode(Envelope(sequence: sent, message: message)),
              let box = try? ChaChaPoly.seal(data, using: key) else { return }
        sent += 1
        frame(box.combined)
    }
    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data { self.buffer.append(data) }
            while self.buffer.count >= 4 {
                let n = self.buffer.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                guard n > 0 && n <= 1_048_576 else { self.close(); return }
                guard self.buffer.count >= 4 + Int(n) else { break }
                let body = Data(self.buffer.dropFirst(4).prefix(Int(n)))
                self.buffer.removeFirst(4 + Int(n))
                guard self.consume(body) else { self.close(); return }
            }
            if done || error != nil { self.close() } else { self.read() }
        }
    }
    private func consume(_ body: Data) -> Bool {
        if !server && challenge.isEmpty {
            guard body.count == 32 else { return false }
            challenge = body; deriveKeys()
            send(Message("hello"))
            return true
        }
        guard let key = receiveKey, let box = try? ChaChaPoly.SealedBox(combined: body),
              let plain = try? ChaChaPoly.open(box, using: key),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: plain),
              envelope.sequence == received else { return false }
        received += 1
        if !authenticated {
            if server {
                guard envelope.message.kind == "hello" else { return false }
                authenticated = true
                onMessage?(envelope.message)
            } else {
                guard envelope.message.kind == "snapshot" else { return false }
                authenticated = true
                onMessage?(envelope.message)
            }
        } else { onMessage?(envelope.message) }
        return true
    }
    func close() { connection.cancel() }
}
