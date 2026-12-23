import Foundation
import AppKit
import SwiftUI

// Session previews are read only after the host user opts in.
final class AgentController: ObservableObject {
    @Published private(set) var activityEnabled = UserDefaults.standard.bool(forKey: "MacScope.agentActivity")
    @Published private(set) var project = UserDefaults.standard.string(forKey: "MacScope.agentProject")
    @Published private(set) var tasksEnabled = UserDefaults.standard.bool(forKey: "MacScope.agentTasks")
    @Published private(set) var activity: [AgentActivity] = []
    @Published private(set) var task: AgentActivity?
    @Published private(set) var running = false
    @Published private(set) var tasks: [PhoneTask] = AgentController.loadTasks()
    var onUpdate: (() -> Void)?
    private var lastBroadcast = Date.distantPast
    private var process: Process?
    private var lastScan = Date.distantPast
    private var scanning = false
    private var taskToken = UUID()
    var snapshot: AgentWorkspace {
        AgentWorkspace(activityEnabled: activityEnabled, project: project, tasksEnabled: tasksEnabled,
                       activity: activity, task: task, running: running, tasks: tasks)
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
        if project != url.path { setTasks(false) }
        project = url.path
        UserDefaults.standard.set(url.path, forKey: "MacScope.agentProject")
    }
    func setTasks(_ enabled: Bool) {
        guard !enabled || project != nil else { return }
        tasksEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "MacScope.agentTasks")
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
    func startTask(_ prompt: String) -> String {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard tasksEnabled, let project, !running, !prompt.isEmpty, prompt.utf8.count <= 16000 else {
            return "Task unavailable. Check host settings and task text."
        }
        let candidates = ["/opt/homebrew/bin/codex", "/usr/local/bin/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"]
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return "Codex CLI not found" }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: project, isDirectory: &isDir), isDir.boolValue else { return "Project folder unavailable" }
        let p = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["--ask-for-approval", "never", "exec", "--json", "--sandbox", "workspace-write", "--skip-git-repo-check", "-C", project, "-"]
        p.currentDirectoryURL = URL(fileURLWithPath: project)
        p.standardInput = input; p.standardOutput = output; p.standardError = errors
        let token = UUID(); taskToken = token
        let id = token.uuidString
        var buffer = Data()
        var lastText: String?
        let readQueue = DispatchQueue(label: "MacScope.codex.events")
        func consume(_ data: Data) {
            buffer.append(data)
            if buffer.count > 1048576 { buffer.removeAll(); return }
            while let newline = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
                guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                      let type = event["type"] as? String else { continue }
                let item = event["item"] as? [String: Any]
                let itemType = item?["type"] as? String
                let text = item?["text"] as? String
                if let text, itemType == "agent_message" { lastText = String(text.suffix(4000)) }
                let status = type == "turn.completed" || type == "turn.failed" ? (lastText ?? type)
                    : text.map { String($0.suffix(4000)) } ?? (itemType ?? type).replacingOccurrences(of: "_", with: " ")
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.taskToken == token else { return }
                    self.task = AgentActivity(id: id, provider: "Codex", project: URL(fileURLWithPath: project).lastPathComponent,
                                              summary: status, updated: Date())
                    self.publishTask(id: id, status: "Running", result: status)
                }
            }
        }
        do { try p.run() } catch { return "Could not launch Codex: " + error.localizedDescription }
        let errorGroup = DispatchGroup()
        var errorTail = Data()
        errorGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { errorGroup.leave() }
            while true {
                let chunk = errors.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                errorTail.append(chunk)
                if errorTail.count > 6000 { errorTail = Data(errorTail.suffix(6000)) }
            }
        }
        process = p; running = true
        task = AgentActivity(id: id, provider: "Codex", project: URL(fileURLWithPath: project).lastPathComponent, summary: "Starting task", updated: Date())
        tasks.insert(PhoneTask(id: id, prompt: prompt, project: URL(fileURLWithPath: project).lastPathComponent,
                               status: "Running", result: "Starting task", created: Date(), updated: Date()), at: 0)
        if tasks.count > 30 { tasks.removeLast(tasks.count - 30) }
        saveTasks(); onUpdate?()
        readQueue.async {
            while true {
                let data = output.fileHandleForReading.availableData
                if data.isEmpty { break }
                consume(data)
            }
            p.waitUntilExit()
            errorGroup.wait()
            let diagnostic = String(decoding: errorTail, as: UTF8.self)
                .replacingOccurrences(of: "(?i)(bearer\\s+|sk-[A-Za-z0-9_-]{8,}|api[_-]?key[=:]\\s*)[^\\s]+", with: "[redacted]", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.taskToken == token else { return }
                self.running = false; self.process = nil
                let prefix = p.terminationStatus == 0 ? "Completed" : "Stopped or failed (exit \(p.terminationStatus))"
                self.task?.summary = prefix + "\n" + (self.task?.summary ?? "")
                if p.terminationStatus != 0, !diagnostic.isEmpty {
                    self.task?.summary = prefix + "\n" + String(diagnostic.suffix(2000))
                }
                self.task?.updated = Date()
                self.publishTask(id: id, status: p.terminationStatus == 0 ? "Completed" : "Failed",
                                 result: self.task?.summary ?? "", persist: true)
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            defer { try? input.fileHandleForWriting.close() }
            do { try input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8)) }
            catch { if p.isRunning { p.terminate() } }
        }
        return "Codex task started"
    }
    func stopTask() -> String {
        guard let process, process.isRunning else { return "No task running" }
        process.terminate()
        return "Stop requested"
    }
}
