import Foundation
import AppKit
import SwiftUI

// Session previews are read only after the host user opts in.
final class AgentController: ObservableObject {
    @Published private(set) var activityEnabled = UserDefaults.standard.bool(forKey: "MacScope.agentActivity")
    @Published private(set) var project = UserDefaults.standard.string(forKey: "MacScope.agentProject")
    @Published private(set) var tasksEnabled = UserDefaults.standard.bool(forKey: "MacScope.agentTasks")
    @Published private(set) var claudeTasksEnabled = UserDefaults.standard.bool(forKey: "MacScope.claudeTasks")
    @Published private(set) var activity: [AgentActivity] = []
    @Published private(set) var task: AgentActivity?
    @Published private(set) var running = false
    @Published private(set) var tasks: [PhoneTask] = AgentController.loadTasks()
    var onUpdate: (() -> Void)?
    private var lastBroadcast = Date.distantPast
    private let runner = LocalCodexServer()
    private let claudeRunner = ClaudePhoneRunner()
    private var lastScan = Date.distantPast
    private var scanning = false
    var snapshot: AgentWorkspace {
        AgentWorkspace(activityEnabled: activityEnabled, project: project, tasksEnabled: tasksEnabled,
                       activity: activity, task: task, running: running, tasks: tasks,
                       claudeTasksEnabled: claudeTasksEnabled)
    }
    private static func loadTasks() -> [PhoneTask] {
        guard let data = UserDefaults.standard.data(forKey: "MacScope.phoneTasks"),
              var tasks = try? JSONDecoder().decode([PhoneTask].self, from: data) else { return [] }
        for i in tasks.indices where tasks[i].status == "Running" { tasks[i].status = "Interrupted" }
        return tasks
    }
    private func saveTasks() {
        if let data = try? JSONEncoder().encode(tasks) { UserDefaults.standard.set(data, forKey: "MacScope.phoneTasks") }
    }
    private func publishTask(id: String, status: String, result: String, persist: Bool = false) {
        guard let i = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[i].status = status; tasks[i].result = String(result.suffix(4000)); tasks[i].updated = Date()
        if persist { saveTasks() }
        if persist || Date().timeIntervalSince(lastBroadcast) > 0.5 {
            lastBroadcast = Date(); onUpdate?()
        }
    }
    func setActivity(_ enabled: Bool) {
        activityEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "MacScope.agentActivity")
        if !enabled { activity = [] }
        lastScan = .distantPast
    }
    func chooseProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the project folder Codex may work in."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if project != url.path { setTasks(false); setClaudeTasks(false) }
        project = url.path
        UserDefaults.standard.set(url.path, forKey: "MacScope.agentProject")
    }
    func setTasks(_ enabled: Bool) {
        guard !enabled || project != nil else { return }
        tasksEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "MacScope.agentTasks")
        if enabled { runner.warm() }
        else if !running { runner.shutdown() }
    }
    func setClaudeTasks(_ enabled: Bool) {
        guard !enabled || project != nil else { return }
        claudeTasksEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "MacScope.claudeTasks")
    }
    func refresh() {
        guard activityEnabled, !scanning, Date().timeIntervalSince(lastScan) > 10 else { return }
        scanning = true; lastScan = Date()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let results = Self.scan()
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanning = false
                if self.activityEnabled { self.activity = results }
            }
        }
    }
    private static func scan() -> [AgentActivity] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let roots = [("Codex", home.appendingPathComponent(".codex/sessions")),
                     ("Claude", home.appendingPathComponent(".claude/projects"))]
        var results: [AgentActivity] = []
        for (provider, root) in roots {
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles]) else { continue }
            var files: [(URL, Date)] = []
            for case let url as URL in enumerator where url.pathExtension == "jsonl" {
                guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      Date().timeIntervalSince(date) < 86400 else { continue }
                files.append((url, date))
            }
            for (url, date) in files.sorted(by: { $0.1 > $1.1 }).prefix(4) {
                guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
                defer { try? handle.close() }
                guard let length = try? handle.seekToEnd() else { continue }
                try? handle.seek(toOffset: length > 131072 ? length - 131072 : 0)
                let data = (try? handle.readToEnd()) ?? Data()
                var summary = "Session updated", project = url.deletingLastPathComponent().lastPathComponent
                for line in data.split(separator: 10) {
                    guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
                    if let cwd = obj["cwd"] as? String { project = URL(fileURLWithPath: cwd).lastPathComponent }
                    let payload = obj["payload"] as? [String: Any] ?? obj
                    if let cwd = payload["cwd"] as? String { project = URL(fileURLWithPath: cwd).lastPathComponent }
                    let message = payload["message"] as? [String: Any] ?? payload
                    let role = message["role"] as? String ?? obj["type"] as? String ?? ""
                    if role == "user" || role == "assistant" {
                        var text = message["content"] as? String
                        if let blocks = message["content"] as? [[String: Any]] {
                            text = blocks.compactMap { block -> String? in
                                if let t = block["text"] as? String { return t }
                                if block["type"] as? String == "tool_use", let name = block["name"] as? String { return "Tool: " + name }
                                return nil
                            }.joined(separator: " ")
                        }
                        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            summary = role.capitalized + ": " + String(text.prefix(360))
                        }
                    }
                    if let type = payload["type"] as? String, type == "agent_message" || type == "user_message",
                       let text = payload["message"] as? String { summary = String(text.prefix(360)) }
                    if payload["type"] as? String == "command_execution" { summary = "Running a command" }
                }
                results.append(AgentActivity(id: provider + ":" + url.lastPathComponent, provider: provider,
                    project: project, summary: summary, updated: date))
            }
        }
        return results.sorted { $0.updated > $1.updated }
    }
    func prepareRunner() {
        if tasksEnabled { runner.warm() }
    }
    func startTask(_ prompt: String) -> String {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard tasksEnabled, let project, !running, !prompt.isEmpty, prompt.utf8.count <= 16000 else {
            return "Task unavailable. Check host settings and task text."
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: project, isDirectory: &isDir), isDir.boolValue else {
            return "Project folder unavailable"
        }
        guard LocalCodexServer.binary != nil else { return "Codex CLI not found" }
        let id = UUID().uuidString
        running = true
        let name = URL(fileURLWithPath: project).lastPathComponent
        task = AgentActivity(id: id, provider: "Codex", project: name, summary: "Starting locally", updated: Date())
        tasks.insert(PhoneTask(id: id, prompt: prompt, project: name, status: "Running",
                               result: "Starting locally", created: Date(), updated: Date()), at: 0)
        if tasks.count > 30 { tasks.removeLast(tasks.count - 30) }
        saveTasks(); onUpdate?()
        runner.start(project: project, prompt: prompt, update: { [weak self] status in
            guard let self, self.running else { return }
            self.task?.summary = status; self.task?.updated = Date()
            self.publishTask(id: id, status: "Running", result: status)
        }, finish: { [weak self] status, result in
            guard let self else { return }
            self.running = false
            if !self.tasksEnabled { self.runner.shutdown() }
            self.task?.summary = result; self.task?.updated = Date()
            self.publishTask(id: id, status: status, result: result, persist: true)
        })
        return "Local Codex task submitted"
    }
    func startClaudeTask(_ input: String) -> String {
        let prompt = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard claudeTasksEnabled, let project, !running, !prompt.isEmpty, prompt.utf8.count <= 16000 else {
            return "Claude task unavailable. Check host settings."
        }
        guard ClaudePhoneRunner.binary != nil else { return "Claude CLI not found." }
        let id = UUID().uuidString
        let name = URL(fileURLWithPath: project).lastPathComponent
        running = true
        task = AgentActivity(id: id, provider: "Claude", project: name, summary: "Starting locally", updated: Date())
        tasks.insert(PhoneTask(id: id, prompt: prompt, project: name, status: "Running", result: "Starting locally",
                               created: Date(), updated: Date(), provider: "Claude"), at: 0)
        if tasks.count > 30 { tasks.removeLast(tasks.count - 30) }
        saveTasks(); onUpdate?()
        claudeRunner.start(project: project, prompt: prompt, update: { [weak self] text in
            guard let self, self.running else { return }
            self.task?.summary = text; self.task?.updated = Date()
            self.publishTask(id: id, status: "Running", result: text)
        }, finish: { [weak self] status, result in
            guard let self else { return }
            self.running = false
            self.task?.summary = result; self.task?.updated = Date()
            self.publishTask(id: id, status: status, result: result, persist: true)
        })
        return "Local Claude task submitted"
    }
    func stopTask() -> String {
        guard running else { return "No task running" }
        if tasks.first?.provider == "Claude" { claudeRunner.interrupt() }
        else { runner.interrupt() }
        return "Stop requested"
    }
}

private final class ClaudePhoneRunner {
    static var binary: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [home + "/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                home + "/.npm-global/bin/claude"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    private var process: Process?
    func start(project: String, prompt: String, update: @escaping (String) -> Void,
               finish: @escaping (String, String) -> Void) {
        guard let binary = Self.binary else { finish("Failed", "Claude CLI not found."); return }
        let p = Process(), output = Pipe()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["-p", "--output-format", "stream-json", "--verbose", "--permission-mode", "acceptEdits", "--", prompt]
        p.currentDirectoryURL = URL(fileURLWithPath: project, isDirectory: true)
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = output; p.standardError = output
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        p.environment = env
        do { try p.run(); process = p }
        catch { finish("Failed", error.localizedDescription); return }
        DispatchQueue.global(qos: .userInitiated).async {
            var buffer = Data(), result = "", failed = false
            func consume(_ line: Data) {
                guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return }
                if obj["type"] as? String == "result" {
                    result = obj["result"] as? String ?? result
                    failed = obj["is_error"] as? Bool ?? false
                } else if obj["type"] as? String == "assistant",
                          let message = obj["message"] as? [String: Any],
                          let blocks = message["content"] as? [[String: Any]] {
                    let text = blocks.compactMap { $0["text"] as? String ?? ($0["name"] as? String).map { "Tool: " + $0 } }.joined(separator: "\n")
                    if !text.isEmpty {
                        result = text
                        let preview = String(text.suffix(4000))
                        DispatchQueue.main.async { update(preview) }
                    }
                }
            }
            while true {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let index = buffer.firstIndex(of: 10) {
                    consume(Data(buffer[..<index]))
                    buffer.removeSubrange(...index)
                }
                if buffer.count > 2_000_000 { buffer.removeAll() }
            }
            if !buffer.isEmpty { consume(buffer) }
            p.waitUntilExit()
            let status = p.terminationReason == .uncaughtSignal ? "Interrupted" : (p.terminationStatus == 0 && !failed ? "Completed" : "Failed")
            let final = String((result.isEmpty ? "Claude exited with status \(p.terminationStatus)." : result).suffix(4000))
            DispatchQueue.main.async { [weak self] in self?.process = nil; finish(status, final) }
        }
    }
    func interrupt() { if let process, process.isRunning { process.terminate() } }
}

// Own a local stdio app-server. Model inference still uses the configured Codex provider.
private final class LocalCodexServer {
    static var binary: String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", home + "/.local/bin/codex",
         home + "/.npm-global/bin/codex",
         "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    private let queue = DispatchQueue(label: "MacScope.local-codex")
    private var process: Process?
    private var input: FileHandle?
    private var generation = UUID()
    private var ready = false
    private var waiters: [(String?) -> Void] = []
    private var nextID = 0
    private var pending: [Int: ([String: Any]?, String?) -> Void] = [:]
    private var buffer = Data()
    private var active: UUID?
    private var threadID: String?
    private var turnID: String?
    private var stopRequested = false
    private var text = ""
    private var update: ((String) -> Void)?
    private var finish: ((String, String) -> Void)?

    func warm() {
        queue.async { self.ensureReady { _ in } }
    }
    func shutdown() {
        queue.async {
            guard self.active == nil else { return }
            self.failServer("Local Codex stopped")
        }
    }
    private func ensureReady(_ callback: @escaping (String?) -> Void) {
        if ready { callback(nil); return }
        waiters.append(callback)
        guard process == nil else { return }
        guard let binary = Self.binary else { failServer("Codex CLI not found"); return }
        let p = Process(), stdin = Pipe(), stdout = Pipe()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["app-server", "--stdio"]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" + (env["PATH"] ?? "")
        p.environment = env
        p.standardInput = stdin; p.standardOutput = stdout; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { failServer("Could not start local Codex: " + error.localizedDescription); return }
        let token = UUID()
        generation = token; process = p; input = stdin.fileHandleForWriting; buffer = Data()
        DispatchQueue.global(qos: .userInitiated).async {
            while true {
                let data = stdout.fileHandleForReading.availableData
                if data.isEmpty { break }
                self.queue.async {
                    guard self.generation == token else { return }
                    self.receive(data)
                }
            }
            p.waitUntilExit()
            self.queue.async {
                guard self.generation == token else { return }
                self.failServer("Local Codex exited (code \(p.terminationStatus)). Check Codex sign-in and installation.")
            }
        }
        request("initialize", ["clientInfo": ["name": "macscope", "title": "MacScope", "version": "1.0"]]) { result, error in
            if let error { self.failServer(error); return }
            guard result != nil else { self.failServer("Codex initialization failed"); return }
            self.notify("initialized", [:])
            self.ready = true
            let callbacks = self.waiters; self.waiters = []
            callbacks.forEach { $0(nil) }
        }
    }
    private func write(_ object: [String: Any]) -> Bool {
        guard let input, var data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        data.append(10)
        do { try input.write(contentsOf: data); return true } catch { return false }
    }
    private func notify(_ method: String, _ params: [String: Any]) {
        _ = write(["method": method, "params": params])
    }
    private func request(_ method: String, _ params: [String: Any],
                         _ callback: @escaping ([String: Any]?, String?) -> Void) {
        nextID += 1
        let id = nextID
        pending[id] = callback
        guard write(["id": id, "method": method, "params": params]) else {
            pending.removeValue(forKey: id)?(nil, "Could not contact local Codex")
            return
        }
        queue.asyncAfter(deadline: .now() + 45) {
            guard self.pending[id] != nil else { return }
            self.failServer("Local Codex timed out during \(method)")
        }
    }
    private func receive(_ data: Data) {
        buffer.append(data)
        guard buffer.count < 8 * 1024 * 1024 else { failServer("Codex response exceeded the buffer limit"); return }
        while let newline = buffer.firstIndex(of: 10) {
            let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
            guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let method = obj["method"] as? String, let id = obj["id"] {
                // Never approve unexpected server requests automatically.
                _ = write(["id": id, "error": ["code": -32601, "message": "Interactive approval is unavailable"]])
                _ = method
            } else if let id = obj["id"] as? Int {
                let error = (obj["error"] as? [String: Any])?["message"] as? String
                pending.removeValue(forKey: id)?(obj["result"] as? [String: Any], error)
            } else if let method = obj["method"] as? String, let params = obj["params"] as? [String: Any] {
                event(method, params)
            }
        }
    }
    private func report(_ message: String) {
        if let update { DispatchQueue.main.async { update(message) } }
    }
    private func complete(_ status: String, _ result: String) {
        let callback = finish
        active = nil; threadID = nil; turnID = nil; stopRequested = false
        update = nil; finish = nil; text = ""
        if let callback { DispatchQueue.main.async { callback(status, result) } }
    }
    private func failServer(_ message: String) {
        generation = UUID(); ready = false
        try? input?.close(); input = nil
        if let process, process.isRunning { process.terminate() }
        process = nil; pending.removeAll(); buffer = Data()
        let callbacks = waiters; waiters = []
        callbacks.forEach { $0(message) }
        if active != nil { complete("Failed", message) }
    }
    func start(project: String, prompt: String, update: @escaping (String) -> Void,
               finish: @escaping (String, String) -> Void) {
        queue.async {
            guard self.active == nil else {
                DispatchQueue.main.async { finish("Failed", "Local Codex is busy") }; return
            }
            let token = UUID()
            self.active = token; self.update = update; self.finish = finish
            self.text = ""; self.stopRequested = false
            self.ensureReady { error in
                guard self.active == token else { return }
                if let error { self.complete("Failed", error); return }
                if self.stopRequested { self.complete("Interrupted", "Stopped before starting"); return }
                self.report("Starting local Codex session")
                self.request("thread/start", ["cwd": project, "sandbox": "workspace-write", "approvalPolicy": "never"]) { result, error in
                    guard self.active == token else { return }
                    guard let thread = result?["thread"] as? [String: Any], let id = thread["id"] as? String else {
                        self.complete("Failed", error ?? "Codex could not start a thread"); return
                    }
                    self.threadID = id
                    if self.stopRequested { self.complete("Interrupted", "Stopped before starting"); return }
                    self.request("turn/start", ["threadId": id, "input": [["type": "text", "text": prompt]]]) { result, error in
                        guard self.active == token else { return }
                        guard let turn = result?["turn"] as? [String: Any], let turnID = turn["id"] as? String else {
                            self.complete("Failed", error ?? "Codex could not start the task"); return
                        }
                        self.turnID = turnID
                        if self.stopRequested { self.sendInterrupt() }
                    }
                }
            }
        }
    }
    private func event(_ method: String, _ params: [String: Any]) {
        guard active != nil, let threadID, params["threadId"] as? String == threadID else { return }
        switch method {
        case "item/agentMessage/delta":
            if let delta = params["delta"] as? String {
                text = String((text + delta).suffix(4000)); report(text)
            }
        case "item/started", "item/completed":
            if let item = params["item"] as? [String: Any], let type = item["type"] as? String {
                if type == "agentMessage", let message = item["text"] as? String {
                    text = String(message.suffix(4000)); report(text)
                } else if method == "item/started" {
                    report(type.replacingOccurrences(of: "_", with: " "))
                }
            }
        case "turn/completed":
            let turn = params["turn"] as? [String: Any] ?? [:]
            let status = turn["status"] as? String
            let error = (turn["error"] as? [String: Any])?["message"] as? String
            if status == "completed" { complete("Completed", text.isEmpty ? "Task completed" : text) }
            else if status == "interrupted" { complete("Interrupted", text.isEmpty ? "Task stopped" : text) }
            else { complete("Failed", error ?? (text.isEmpty ? "Codex task failed" : text)) }
        default: break
        }
    }
    func interrupt() {
        queue.async {
            guard self.active != nil else { return }
            self.stopRequested = true
            if self.turnID != nil { self.sendInterrupt() }
        }
    }
    private func sendInterrupt() {
        guard let threadID, let turnID else { return }
        request("turn/interrupt", ["threadId": threadID, "turnId": turnID]) { _, error in
            if let error { self.report("Stop request failed: " + error) }
        }
    }
}
