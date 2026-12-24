import SwiftUI
import UIKit
import UniformTypeIdentifiers

private let ink = Color(red: 0.035, green: 0.055, blue: 0.075)
private let panel = Color(red: 0.065, green: 0.09, blue: 0.115)
private let line = Color(red: 0.14, green: 0.21, blue: 0.25)
private let cyan = Color(red: 0.24, green: 0.91, blue: 0.91)
private let lime = Color(red: 0.73, green: 0.95, blue: 0.40)
private let muted = Color(red: 0.53, green: 0.64, blue: 0.70)
private let amber = Color(red: 1, green: 0.69, blue: 0.33)

private struct ScopePrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(cyan.opacity(isEnabled ? (configuration.isPressed ? 0.72 : 1) : 0.35),
                        in: RoundedRectangle(cornerRadius: 9))
    }
}

@main struct MacScopePhone: App {
    @StateObject private var client = ScopeClient()
    var body: some Scene { WindowGroup { Dashboard().environmentObject(client).preferredColorScheme(.dark).tint(cyan) } }
}

struct Dashboard: View {
    @EnvironmentObject var client: ScopeClient
    @State private var tab = 0
    @State private var selected: AppProcess?
    @State private var approval: Approval?
    @State private var key = ""
    @State private var remoteIP = UserDefaults.standard.string(forKey: "MacScope.remoteHost") ?? ""
    @State private var search = ""
    @State private var showAllProcesses = false
    @State private var sortByMemory = false
    @State private var inspectSample: Int?
    @State private var composeTask = false
    @State private var taskPrompt = ""
    @State private var taskProvider = "Codex"
    @State private var projectPath = ""
    @State private var gitText = ""
    @State private var gitEntries: [ProjectEntry] = []
    @State private var fileEntries: [ProjectEntry] = []
    @State private var projectMessage = ""
    @State private var downloaded: URL?
    @State private var importing = false
    @State private var uploadData: Data?
    @State private var uploadName = ""
    @State private var fileSearch = ""
    private let tabs = [("Monitor", "waveform.path"), ("Hardware", "cpu"), ("Apps", "square.stack.3d.up"),
                        ("AI", "sparkles"), ("Inbox", "bell.badge"), ("Link", "link"), ("Agents", "terminal"),
                        ("Screen", "display"), ("Siri", "waveform.circle"), ("Git", "arrow.triangle.branch"),
                        ("Files", "folder")]
    var body: some View {
        ZStack {
            ink.ignoresSafeArea()
            GridBackground().ignoresSafeArea()
            HStack(spacing: 0) {
                rail
                Rectangle().fill(line).frame(width: 1)
                VStack(spacing: 0) {
                    header
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            switch tab {
                            case 0: if client.connected { monitor } else { disconnected }
                            case 1: if client.connected { hardware } else { disconnected }
                            case 2: if client.connected { apps } else { disconnected }
                            case 3: if client.connected { aiUsage } else { disconnected }
                            case 4: if client.connected { inbox } else { disconnected }
                            case 6: if client.connected { agents } else { disconnected }
                            case 7: if client.connected { RemoteScreenView(client: client) } else { disconnected }
                            case 8: if client.connected { siriPanel } else { disconnected }
                            case 9: if client.connected { gitPanel } else { disconnected }
                            case 10: if client.connected { filesPanel } else { disconnected }
                            default: link
                            }
                        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            if !client.notice.isEmpty {
                VStack { Spacer(); Text(client.notice).font(.caption.monospaced()).padding(10).background(line, in: Capsule()) }.padding(8)
            }
        }
        .alert("Manage app", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            if let app = selected {
                Button("Quit") { client.send(Command("quit", pid: app.pid, bundle: app.bundle)); selected = nil }
                Button("Force quit", role: .destructive) { client.send(Command("forceQuit", pid: app.pid, bundle: app.bundle)); selected = nil }
            }
            Button("Cancel", role: .cancel) { selected = nil }
        } message: { Text("Close \(selected?.name ?? "this app")? Force quit may discard unsaved work.") }
        .sheet(item: $approval) { a in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        tag("PERMISSION REQUEST", "shield.lefthalf.filled", amber)
                        Text(a.provider).font(.title.bold())
                        Text(a.title).font(.headline)
                        Text(a.detail).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(14).background(panel, in: RoundedRectangle(cornerRadius: 12))
                        HStack {
                            Button("Allow once") { decide(a, true) }.buttonStyle(ScopePrimaryButtonStyle())
                            Button("Deny", role: .destructive) { decide(a, false) }.buttonStyle(.bordered)
                        }
                    }.padding(20)
                }.background(ink).navigationTitle("Review request").navigationBarTitleDisplayMode(.inline)
            }
            .preferredColorScheme(.dark)
            .presentationBackground(ink)
        }
        .sheet(isPresented: $composeTask) {
            NavigationStack {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Project · \(client.snapshot.agentWorkspace?.project ?? "Unavailable")")
                        .font(.caption.monospaced()).foregroundStyle(muted)
                    Picker("Provider", selection: $taskProvider) {
                        if client.snapshot.agentWorkspace?.tasksEnabled == true { Text("Codex").tag("Codex") }
                        if client.snapshot.agentWorkspace?.claudeTasksEnabled == true { Text("Claude").tag("Claude") }
                    }.pickerStyle(.segmented)
                    TextEditor(text: $taskPrompt).font(.body).scrollContentBackground(.hidden)
                        .padding(8).background(panel, in: RoundedRectangle(cornerRadius: 10))
                    Text("The selected agent can modify files in the project.")
                        .font(.caption).foregroundStyle(amber)
                    HStack {
                        Button("Cancel") { composeTask = false }
                        Spacer()
                        Button("Start task") {
                            var command = Command(taskProvider == "Claude" ? "startClaude" : "startCodex"); command.prompt = taskPrompt
                            client.send(command); composeTask = false; taskPrompt = ""
                        }.buttonStyle(ScopePrimaryButtonStyle())
                            .disabled(taskPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || taskPrompt.utf8.count > 16000)
                    }
                }.padding(16).background(ink).navigationTitle("New agent task").navigationBarTitleDisplayMode(.inline)
            }
            .preferredColorScheme(.dark)
            .presentationBackground(ink)
        }
        .onChange(of: tab) { _, next in
            guard client.connected else { return }
            projectMessage = ""
            if next == 9 { requestProject("projectGit") }
            if next == 10 { requestProject("projectFiles", path: projectPath) }
        }
        .onReceive(client.$projectReply) { reply in
            guard let reply else { return }
            projectMessage = reply.text
            if reply.kind == "projectGit" {
                gitText = reply.text
                if reply.path.isEmpty { gitEntries = reply.entries ?? [] }
            } else if reply.kind == "projectFiles" {
                projectPath = reply.path; fileEntries = reply.entries ?? []; downloaded = nil
            } else if reply.kind == "projectRead", let data = reply.data {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent(URL(fileURLWithPath: reply.path).lastPathComponent)
                if (try? data.write(to: url)) != nil { downloaded = url; projectMessage = "Ready to share or save." }
            } else if reply.kind == "projectWrite" { requestProject("projectFiles", path: projectPath) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 500000,
                  let data = try? Data(contentsOf: url), data.count <= 500000 else {
                projectMessage = "Choose a file up to 500 KB."; return
            }
            uploadName = url.lastPathComponent; uploadData = data
        }
        .alert("Upload file?", isPresented: Binding(get: { uploadData != nil }, set: { if !$0 { uploadData = nil } })) {
            Button("Upload") {
                if let data = uploadData {
                    var command = Command("projectWrite")
                    command.path = projectPath.isEmpty ? uploadName : projectPath + "/" + uploadName
                    command.fileData = data; client.send(command)
                }
                uploadData = nil
            }
            Button("Cancel", role: .cancel) { uploadData = nil }
        } message: { Text("Create \(uploadName) in the current Mac folder. Existing files will be preserved.") }
        .onChange(of: client.snapshot.approvals.map(\.id)) { old, new in
            guard client.connected, approval == nil, let id = new.first(where: { !old.contains($0) }) else { return }
            approval = client.snapshot.approvals.first { $0.id == id }
        }
        .onChange(of: client.connected) { _, connected in
            if connected { tab = 0 }
        }
        .onAppear { key = client.savedKey(); client.browse() }
    }
    private var rail: some View {
        VStack(spacing: 5) {
            Image(systemName: "waveform.path.ecg").font(.system(size: 23, weight: .bold))
                .foregroundStyle(cyan).frame(height: 36)
            ScrollView(showsIndicators: false) { VStack(spacing: 5) { ForEach(tabs.indices, id: \.self) { i in
                Button { withAnimation(.easeInOut(duration: 0.15)) { tab = i } } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tabs[i].1).font(.system(size: 17, weight: .semibold))
                        Text(tabs[i].0).font(.system(size: 9, weight: .semibold, design: .monospaced))
                    }.foregroundStyle(tab == i ? cyan : muted)
                        .frame(width: 57, height: 43)
                        .background(tab == i ? cyan.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
                }
            } } }
            Spacer(minLength: 0)
        }.padding(.horizontal, 5).padding(.top, 3).frame(width: 68).background(panel)
    }
    private var header: some View {
        HStack(spacing: 10) {
            Text("MacScope").font(.system(size: 19, weight: .bold, design: .rounded))
            Rectangle().fill(line).frame(width: 1, height: 20)
            Text(client.connected ? client.snapshot.host : "Local connection")
                .font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(muted).lineLimit(1)
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                Circle().fill(client.connected ? lime : amber).frame(width: 7, height: 7)
                Text(client.connected ? "LIVE" : client.connecting ? "CONNECTING" : "OFFLINE")
            }.font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(client.connected ? lime : amber)
        }.padding(.horizontal, 15).frame(height: 42).background(panel.opacity(0.85))
    }
    private func tag(_ title: String, _ icon: String, _ color: Color = cyan) -> some View {
        Label(title, systemImage: icon).font(.system(size: 10, weight: .bold, design: .monospaced))
            .tracking(0.7).foregroundStyle(color)
    }
    private func box<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8, content: content)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(12).background(panel, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).stroke(line, lineWidth: 1))
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 3) {
                    ForEach(0..<3) { i in
                        Capsule().fill(cyan.opacity(0.35 - Double(i) * 0.08))
                            .frame(width: 3, height: 3)
                    }
                }.padding(7).allowsHitTesting(false).accessibilityHidden(true)
            }
    }
    private func value(_ text: String, color: Color = .white) -> some View {
        Text(text).font(.system(size: 25, weight: .bold, design: .monospaced))
            .foregroundStyle(color).lineLimit(1).minimumScaleFactor(0.55)
    }
    private func detail(_ text: String) -> some View {
        Text(text).font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(muted).lineLimit(2).minimumScaleFactor(0.75)
    }
    private func bar(_ percent: Double, _ color: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(line)
                Capsule().fill(color).frame(width: geo.size.width * min(1, max(0, percent / 100)))
            }
        }.frame(height: 5)
    }
    private func percent(_ x: Double?) -> String { x.map { String(format: "%.0f%%", $0) } ?? "—" }
    private func number(_ x: Double?, _ unit: String) -> String { x.map { String(format: "%.1f %@", $0, unit) } ?? "—" }
    private func size(_ n: UInt64?) -> String { n.map { String(format: "%.1f GB", Double($0) / 1_000_000_000) } ?? "—" }
    private func rate(_ n: Double?) -> String {
        guard let n else { return "—" }
        return n >= 1_000_000 ? String(format: "%.1f MB/s", n / 1_000_000) : String(format: "%.1f KB/s", n / 1_000)
    }
    private func grid<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9, alignment: .top), count: 3), spacing: 9, content: content)
    }
    private var monitor: some View {
        let s = client.snapshot
        let h = s.hardware ?? Hardware()
        let mem = s.memoryTotal > 0 ? Double(s.memoryUsed) / Double(s.memoryTotal) * 100 : 0
        return VStack(alignment: .leading, spacing: 10) {
            telemetryScope(cpu: s.cpu, cores: s.cores, available: !h.coreLoads.isEmpty)
            grid {
                box {
                    tag("CPU", "cpu")
                    value(h.coreLoads.isEmpty ? "—" : percent(s.cpu), color: cyan)
                    Sparkline(values: client.history, color: cyan).frame(height: 25)
                    detail("\(s.cores) logical cores")
                }
                box {
                    tag("MEMORY", "memorychip", lime)
                    value(percent(mem), color: lime)
                    bar(mem, lime)
                    detail("\(size(s.memoryUsed)) / \(size(s.memoryTotal))")
                    detail("Pressure · \(h.memoryPressure ?? "Unavailable")")
                }
                box {
                    tag("TEMPERATURE", "thermometer.medium", amber)
                    value(s.temperature.map { String(format: "%.1f°C", $0) } ?? "—", color: amber)
                    detail("CPU sensor")
                    detail("Thermal · \(s.thermal)")
                }
                box {
                    tag("GPU", "square.stack.3d.up", cyan)
                    value(percent(h.gpuPercent), color: cyan)
                    bar(h.gpuPercent ?? 0, cyan)
                    detail("Active · \(number(h.gpuFrequency, "MHz"))")
                    detail("Temp · \(number(h.gpuTemperature, "°C"))")
                }
                box {
                    tag("STORAGE", "internaldrive", lime)
                    value(size(h.diskUsed))
                    detail("of \(size(h.diskTotal))")
                    detail("R \(rate(h.diskRead))")
                    detail("W \(rate(h.diskWrite))")
                }
                box {
                    tag("NETWORK", "network", cyan)
                    detail("RECEIVE")
                    value(rate(h.networkIn), color: cyan)
                    detail("SEND · \(rate(h.networkOut))")
                }
                box {
                    tag("POWER", "bolt.fill", amber)
                    value(number(h.systemPower, "W"), color: amber)
                    detail("CPU \(number(h.cpuPower, "W"))")
                    detail("GPU \(number(h.gpuPower, "W"))")
                }
                box {
                    tag("BATTERY", "battery.100percent", lime)
                    value(percent(h.batteryPercent), color: lime)
                    if let p = h.batteryPercent { bar(p, lime) }
                    detail(h.batteryCharging == true ? "Charging" : h.batteryPlugged == true ? "On power" : h.batteryPercent == nil ? "Unavailable" : "On battery")
                }
                box {
                    tag("SENSORS", "dot.radiowaves.left.and.right", amber)
                    detail(h.sensorStatus ?? "Sensor unavailable")
                    detail(h.fanRPM.isEmpty ? "Fan · unavailable" : "Fan · " + h.fanRPM.map { String(format: "%.0f RPM", $0) }.joined(separator: ", "))
                    detail("Swap · \(size(h.swapUsed))")
                }
            }
            box {
                tag("AI USAGE", "sparkles")
                ForEach(s.usage) { u in
                    HStack { detail("\(u.provider) · \(u.window)"); Spacer(); detail(percent(u.percent)) }
                    bar(u.percent, u.provider == "Claude" ? amber : cyan)
                    HStack {
                        Text("Reported ").font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
                        Text(u.updated, style: .relative).font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
                        Spacer()
                        if let reset = u.resets {
                            Text("Resets ") + Text(reset, style: .relative)
                        }
                    }.font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
                }
                if !s.usage.contains(where: { $0.provider == "Claude" }) {
                    detail(claudeHint)
                }
            }
        }
    }
    private func telemetryScope(cpu: Double, cores: Int, available: Bool) -> some View {
        let samples = client.history
        let index = inspectSample.flatMap { samples.indices.contains($0) ? $0 : nil }
        return HStack(spacing: 12) {
            CPUOrbit(load: available ? cpu : nil)
                .frame(width: 85, height: 85)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    tag("CPU SIGNAL", "waveform.path.ecg")
                    Spacer()
                    Text(index.map { "SAMPLE \($0 + 1)" } ?? "LIVE TRACE")
                        .font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(muted)
                }
                HStack(alignment: .firstTextBaseline) {
                    value(available ? percent(index.map { samples[$0] } ?? cpu) : "—", color: cyan)
                    Spacer()
                    detail("\(cores) logical cores")
                }
                GeometryReader { geo in
                    SignalTrace(values: samples, selected: index)
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                            guard !samples.isEmpty else { return }
                            let fraction = min(1, max(0, gesture.location.x / max(1, geo.size.width)))
                            inspectSample = Int((fraction * CGFloat(samples.count - 1)).rounded())
                        }.onEnded { _ in inspectSample = nil })
                }.frame(height: 42)
            }
        }
        .padding(12)
        .background(LinearGradient(colors: [Color(red: 0.06, green: 0.15, blue: 0.18), panel], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(cyan.opacity(0.28), lineWidth: 1))
    }
    private var hardware: some View {
        let s = client.snapshot
        let h = s.hardware ?? Hardware()
        return VStack(alignment: .leading, spacing: 10) {
            tag("HARDWARE DETAILS", "cpu")
            box {
                tag("LOGICAL CPU CORES", "cpu")
                if h.coreLoads.isEmpty { detail("Collecting core samples") }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 8), spacing: 5) {
                    ForEach(Array(h.coreLoads.enumerated()), id: \.offset) { i, load in
                        VStack(spacing: 3) {
                            detail("C\(i + 1)")
                            RoundedRectangle(cornerRadius: 3).fill(line)
                                .overlay(alignment: .bottom) {
                                    RoundedRectangle(cornerRadius: 3).fill(cyan)
                                        .frame(height: max(2, 24 * min(1, max(0, load / 100))))
                                }.frame(height: 24)
                            Text(percent(load)).font(.system(size: 9, design: .monospaced)).foregroundStyle(cyan)
                        }
                    }
                }
            }
            grid {
                box {
                    tag("PROCESSOR", "cpu")
                    detail(h.chip ?? "Unknown chip")
                    ForEach(h.tiers) { t in
                        detail("\(t.label) · \(number(t.frequencyMHz, "MHz"))")
                        if let p = t.activePercent { bar(p, cyan) }
                    }
                }
                box {
                    tag("MEMORY", "memorychip", lime)
                    detail("Used · \(size(s.memoryUsed))")
                    detail("Total · \(size(s.memoryTotal))")
                    detail("Swap · \(size(h.swapUsed)) / \(size(h.swapTotal))")
                    detail("Pressure · \(h.memoryPressure ?? "—")")
                }
                box {
                    tag("SYSTEM", "desktopcomputer")
                    detail(h.os ?? "—")
                    detail("Uptime · \(Int(s.uptime / 3600)) h")
                    detail("Thermal · \(s.thermal)")
                    detail("Battery cycles · \(h.batteryCycles.map(String.init) ?? "—")")
                }
                box {
                    tag("POWER", "bolt.fill", amber)
                    detail("System · \(number(h.systemPower, "W"))")
                    detail("CPU · \(number(h.cpuPower, "W"))")
                    detail("GPU · \(number(h.gpuPower, "W"))")
                    detail("Neural · \(number(h.neuralPower, "W"))")
                }
                box {
                    tag("DISK I/O", "internaldrive", lime)
                    detail("Read · \(rate(h.diskRead))")
                    detail("Write · \(rate(h.diskWrite))")
                    detail("Used · \(size(h.diskUsed))")
                    detail("Total · \(size(h.diskTotal))")
                }
                box {
                    tag("NETWORK", "network")
                    detail("Receive · \(rate(h.networkIn))")
                    detail("Send · \(rate(h.networkOut))")
                    detail(h.sensorStatus ?? "Sensor unavailable")
                }
            }
        }
    }
    private var aiUsage: some View {
        VStack(alignment: .leading, spacing: 10) {
            tag("AI USAGE", "sparkles")
            HStack(alignment: .top, spacing: 9) {
                providerUsage("Claude", color: amber)
                providerUsage("Codex", color: cyan)
            }
            let other = Set(client.snapshot.usage.map(\.provider)).subtracting(["Claude", "Codex"]).sorted()
            ForEach(other, id: \.self) { provider in
                providerUsage(provider, color: lime)
            }
        }
    }
    private func providerUsage(_ provider: String, color: Color) -> some View {
        let windows = client.snapshot.usage.filter { $0.provider == provider }
        return box {
            tag(provider.uppercased(), "sparkles", color)
            if windows.isEmpty {
                detail(provider == "Claude"
                    ? claudeHint
                    : "Check Codex sign-in and the usage switch in MacScopeHost.")
            }
            ForEach(windows) { u in
                HStack {
                    detail(u.window)
                    Spacer()
                    value(percent(u.percent), color: color)
                }
                bar(u.percent, color)
                if let reset = u.resets {
                    (Text("Resets ") + Text(reset, style: .relative))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
                }
                (Text("Reported ") + Text(u.updated, style: .relative))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
            }
        }
    }
    private var claudeHint: String {
        if client.snapshot.claudeState == "noLimits" {
            return "Setup enabled · Claude Code ran without reporting account limits. Check your plan and Claude Code sign-in."
        }
        switch client.snapshot.claudeConfigured {
        case true?: return "Setup enabled · Waiting for Claude Code to report usage. Restart Claude Code and send a message."
        case false?: return "Enable Claude usage in MacScopeHost, then use Claude Code."
        case nil: return "Update MacScopeHost to see Claude setup status."
        }
    }
    private var apps: some View {
        VStack(alignment: .leading, spacing: 10) {
            tag("PROCESS EXPLORER", "square.stack.3d.up")
            HStack {
                Picker("Process view", selection: $showAllProcesses) {
                    Text("Applications").tag(false)
                    Text("All processes").tag(true)
                }.pickerStyle(.segmented)
                Button { sortByMemory.toggle() } label: {
                    Image(systemName: sortByMemory ? "memorychip" : "cpu")
                }.buttonStyle(.bordered).tint(cyan)
            }
            TextField("Filter by name", text: $search).padding(9).background(panel, in: RoundedRectangle(cornerRadius: 8))
            if showAllProcesses {
                let samples = (client.snapshot.allProcesses ?? [])
                    .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
                    .sorted { sortByMemory ? $0.memoryMB > $1.memoryMB : $0.cpu > $1.cpu }
                detail("Read-only system processes · \(samples.count)")
                LazyVStack(spacing: 6) {
                    ForEach(samples) { p in
                        box {
                            HStack {
                                Text(p.name).font(.headline).lineLimit(1)
                                Spacer()
                                detail(String(format: "%.1f%% CPU", p.cpu))
                            }
                            detail("PID \(p.pid) · \(Int(p.memoryMB)) MB")
                        }
                    }
                }
            } else {
                let apps = client.snapshot.processes
                    .filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
                    .sorted { sortByMemory ? $0.memoryMB > $1.memoryMB : $0.cpu > $1.cpu }
                LazyVStack(spacing: 6) {
                    ForEach(apps) { app in
                        Button { selected = app } label: {
                            box {
                                HStack {
                                    Text(app.name).font(.headline).foregroundStyle(.white)
                                    Spacer()
                                    Text(String(format: "%.1f%% CPU", app.cpu)).font(.caption.monospaced()).foregroundStyle(cyan)
                                    Image(systemName: "ellipsis").foregroundStyle(muted)
                                }
                                detail("PID \(app.pid) · \(Int(app.memoryMB)) MB")
                            }
                        }
                    }
                }
            }
        }
    }
    private var inbox: some View {
        VStack(alignment: .leading, spacing: 10) {
            tag("PERMISSION INBOX", "shield.checkered", amber)
            if client.snapshot.approvals.isEmpty { box { Text("No pending requests").font(.headline); detail("Connected integrations can send requests here.") } }
            ForEach(client.snapshot.approvals) { a in
                Button { approval = a } label: {
                    box {
                        tag(a.provider, "lock.shield", amber)
                        Text(a.title).font(.headline).foregroundStyle(.white)
                        detail("Review request →")
                    }
                }
            }
        }
    }
    private var agents: some View {
        let workspace = client.snapshot.agentWorkspace
        return VStack(alignment: .leading, spacing: 10) {
            tag("AGENT WORKSPACE", "terminal")
            if let workspace {
                box {
                    tag("AGENT CONTROL", "play.circle", cyan)
                    detail(workspace.project ?? "Choose a project in MacScopeHost.")
                    HStack {
                        Button("New task") {
                            taskProvider = workspace.tasksEnabled ? "Codex" : "Claude"
                            composeTask = true
                        }.buttonStyle(ScopePrimaryButtonStyle())
                            .disabled((!workspace.tasksEnabled && workspace.claudeTasksEnabled != true) || workspace.running)
                        if workspace.running {
                            Button("Stop", role: .destructive) { client.send(Command("stopCodex")) }.buttonStyle(.bordered)
                        }
                    }
                    if !workspace.tasksEnabled && workspace.claudeTasksEnabled != true { detail("Enable phone tasks in MacScopeHost.") }
                    Toggle("Task completion alerts", isOn: Binding(get: { client.alertsEnabled }, set: { client.setTaskAlerts($0) }))
                        .font(.caption)
                    if let pending = client.pendingPrompt {
                        tag("SENDING", "clock", amber)
                        Text(pending).font(.system(size: 12, design: .monospaced))
                    }
                }
                tag("PHONE TASKS", "terminal")
                if let tasks = workspace.tasks {
                    if tasks.isEmpty { detail("Your phone tasks will appear here.") }
                    ForEach(tasks) { task in
                        box {
                            HStack {
                                tag((task.provider ?? "Codex").uppercased() + " · " + task.status.uppercased(), "waveform.path", task.status == "Running" ? lime : muted)
                                Spacer()
                                Text(task.created, style: .relative).font(.caption.monospaced()).foregroundStyle(muted)
                            }
                            Text(task.prompt).font(.headline).textSelection(.enabled)
                            detail(task.project)
                            Text(task.result).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                } else if let task = workspace.task {
                    box {
                        tag("LAST TASK", "waveform.path", muted)
                        Text(task.summary).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    }
                }
                tag("RECENT SESSIONS", "clock.arrow.circlepath")
                if !workspace.activityEnabled { detail("Enable activity sharing in MacScopeHost.") }
                else if workspace.activity.isEmpty { detail("No recent local sessions found.") }
                ForEach(workspace.activity) { item in
                    box {
                        tag(item.provider.uppercased(), "sparkles", item.provider == "Claude" ? amber : cyan)
                        Text(item.project).font(.headline)
                        Text(item.summary).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        Text(item.updated, style: .relative).font(.caption.monospaced()).foregroundStyle(muted)
                    }
                }
            } else { detail("Update MacScopeHost to use the agent workspace.") }
        }
    }
    private func requestProject(_ kind: String, path: String = "") {
        var command = Command(kind); command.path = path
        client.send(command)
    }
    private var gitPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            tag("GIT DASHBOARD", "arrow.triangle.branch")
            box {
                HStack {
                    Text("Repository status").font(.headline)
                    Spacer()
                    Button("Refresh") { requestProject("projectGit") }.buttonStyle(.bordered)
                }
                if !projectMessage.isEmpty { detail(projectMessage) }
                if !gitText.isEmpty {
                    Text(gitText).font(.system(size: 12, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                } else { detail("Enable project tools in MacScopeHost.") }
            }
            tag("CHANGED FILES", "doc.text")
            ForEach(gitEntries) { entry in
                Button { requestProject("projectGit", path: entry.path) } label: {
                    box { Text(entry.name).font(.system(size: 12, design: .monospaced)).foregroundStyle(cyan) }
                }
            }
        }
    }
    private var filesPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            tag("PROJECT FILES", "folder")
            box {
                Text(projectPath.isEmpty ? "Project root" : projectPath).font(.headline)
                TextField("Filter this folder", text: $fileSearch)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    if !projectPath.isEmpty {
                        Button("Up") {
                            let parent = (projectPath as NSString).deletingLastPathComponent
                            requestProject("projectFiles", path: parent)
                        }.buttonStyle(.bordered)
                    }
                    Button("Refresh") { requestProject("projectFiles", path: projectPath) }.buttonStyle(.bordered)
                    Button("Upload") { importing = true }.buttonStyle(ScopePrimaryButtonStyle())
                }
                if !projectMessage.isEmpty { detail(projectMessage) }
                if let downloaded { ShareLink(item: downloaded) { Label("Save or share file", systemImage: "square.and.arrow.up") } }
            }
            ForEach(fileEntries.filter { fileSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(fileSearch) }) { entry in
                Button {
                    requestProject(entry.directory ? "projectFiles" : "projectRead", path: entry.path)
                } label: {
                    box {
                        HStack {
                            Image(systemName: entry.directory ? "folder" : "doc").foregroundStyle(cyan)
                            Text(entry.name).font(.system(size: 13, design: .monospaced)).foregroundStyle(.white)
                            Spacer()
                            Image(systemName: entry.directory ? "chevron.right" : "arrow.down.circle").foregroundStyle(muted)
                        }
                    }
                }
            }
        }
    }
    private var siriPanel: some View {
        let access = client.snapshot.siriAccess
        return box {
            tag("MAC SIRI", "waveform.circle", cyan)
            Text("Open Siri on your Mac").font(.title3.bold())
            detail(access?.status ?? "Update MacScopeHost to enable Siri access.")
            Button("Open Siri") { client.send(Command("openSiri")) }
                .buttonStyle(ScopePrimaryButtonStyle()).disabled(access?.enabled != true)
            Text("Enable Siri access in MacScopeHost first. Open Screen to see Siri and enter a request.")
                .font(.caption).foregroundStyle(muted)
            Button("Open Mac screen") { tab = 7 }.buttonStyle(.bordered)
        }
    }
    private func decide(_ a: Approval, _ allow: Bool) {
        client.send(Command("decision", requestID: a.id, allow: allow)); approval = nil
    }
    private var disconnected: some View {
        box {
            tag("CONNECTION REQUIRED", "link", amber)
            Text("Connect to your Mac").font(.title2.bold())
            detail("Run MacScopeHost on your Mac, then pair over the same local network.")
            Button("Open Link") { tab = 5 }.buttonStyle(ScopePrimaryButtonStyle())
        }
    }
    private var link: some View {
        VStack(alignment: .leading, spacing: 10) {
            tag("CONNECTION CONTROL", "link")
            box {
                Text(client.connected ? "Connected to \(client.snapshot.host)" : "Pair a Mac").font(.title2.bold())
                detail(client.status)
                if client.connected {
                    Button("Disconnect") { client.disconnect() }.buttonStyle(.bordered)
                } else {
                    detail("Copy the pairing key from MacScopeHost on your Mac.")
                    SecureField("64-character pairing key", text: $key)
                        .font(.system(size: 12, design: .monospaced)).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().padding(9).background(ink, in: RoundedRectangle(cornerRadius: 8))
                    if client.hosts.isEmpty { detail("Searching for Macs on the local network…") }
                    ForEach(client.hosts, id: \.self) { host in
                        Button { client.connect(host, key: key) } label: {
                            Label(ScopeClient.name(host), systemImage: "desktopcomputer").foregroundStyle(cyan)
                        }.disabled(client.connecting)
                    }
                    Divider().overlay(line)
                    tag("REMOTE VIA TAILSCALE", "network")
                    detail("Connect Tailscale on both devices, then enter the Mac’s Tailscale IPv4 address.")
                    TextField("100.x.y.z", text: $remoteIP)
                        .font(.system(size: 13, design: .monospaced)).keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .padding(9).background(ink, in: RoundedRectangle(cornerRadius: 8))
                    Button("Connect remotely") { client.connectRemote(remoteIP, key: key) }
                        .buttonStyle(ScopePrimaryButtonStyle()).disabled(client.connecting)
                }
            }
        }
    }
}

private struct CPUOrbit: View {
    let load: Double?
    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) * 0.44
            for tick in 0..<60 {
                let angle = Double(tick) * .pi / 30 - .pi / 2
                let inner = radius * (tick % 5 == 0 ? 0.77 : 0.85)
                var path = Path()
                path.move(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
                path.addLine(to: CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius))
                let active = Double(tick) / 60 < (load ?? 0) / 100
                ctx.stroke(path, with: .color(active ? cyan : line), lineWidth: tick % 5 == 0 ? 2 : 1)
            }
            let ring = Path(ellipseIn: CGRect(x: center.x - radius * 0.66, y: center.y - radius * 0.66, width: radius * 1.32, height: radius * 1.32))
            ctx.stroke(ring, with: .color(cyan.opacity(0.3)), lineWidth: 1)
            ctx.draw(Text("CPU").font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundColor(cyan), at: center)
        }
        .accessibilityHidden(true)
    }
}

private struct SignalTrace: View {
    let values: [Double]
    let selected: Int?
    var body: some View {
        Canvas { ctx, size in
            for i in 0...3 {
                let y = size.height * CGFloat(i) / 3
                var grid = Path(); grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(grid, with: .color(line), lineWidth: 0.6)
            }
            guard values.count > 1 else { return }
            func point(_ i: Int) -> CGPoint {
                CGPoint(x: size.width * CGFloat(i) / CGFloat(values.count - 1), y: size.height * (1 - min(100, max(0, values[i])) / 100))
            }
            var trace = Path(); trace.move(to: point(0))
            for i in 1..<values.count { trace.addLine(to: point(i)) }
            var fill = trace
            fill.addLine(to: CGPoint(x: size.width, y: size.height)); fill.addLine(to: CGPoint(x: 0, y: size.height)); fill.closeSubpath()
            ctx.fill(fill, with: .linearGradient(Gradient(colors: [cyan.opacity(0.35), cyan.opacity(0.02)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(trace, with: .color(cyan), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
            let i = selected.flatMap { values.indices.contains($0) ? $0 : nil } ?? (values.count - 1)
            let p = point(i)
            if selected != nil {
                var cursor = Path(); cursor.move(to: CGPoint(x: p.x, y: 0)); cursor.addLine(to: CGPoint(x: p.x, y: size.height))
                ctx.stroke(cursor, with: .color(cyan.opacity(0.6)), lineWidth: 1)
            }
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(cyan))
        }
    }
}

private struct Sparkline: View {
    let values: [Double]
    let color: Color
    var body: some View {
        Canvas { ctx, size in
            for i in 1..<4 {
                var p = Path(); let y = size.height * CGFloat(i) / 4
                p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(p, with: .color(line), lineWidth: 0.7)
            }
            guard values.count > 1 else { return }
            var p = Path()
            for (i, v) in values.enumerated() {
                let pt = CGPoint(x: size.width * CGFloat(i) / CGFloat(values.count - 1), y: size.height * (1 - CGFloat(min(100, max(0, v))) / 100))
                if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
            }
            ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
        }
    }
}
private struct GridBackground: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            for x in stride(from: 0.0, through: size.width, by: 28) { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)) }
            for y in stride(from: 0.0, through: size.height, by: 28) { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)) }
            ctx.stroke(p, with: .color(line.opacity(0.22)), lineWidth: 0.5)
        }
    }
}

private struct RemoteScreenView: View {
    @ObservedObject var client: ScopeClient
    @State private var rightClick = false
    @State private var cursor = CGPoint(x: 0.5, y: 0.5)
    @State private var keyboard = false
    @State private var typed = ""
    @State private var confirmEnd = false
    @State private var ended = false
    @State private var zoom = false
    private var access: ScreenAccess? { client.snapshot.screenAccess }
    private func send(_ input: ScreenInput) {
        guard access?.sharing == true, access?.control == true else { return }
        var command = Command("screenInput"); command.screenInput = input
        client.send(command)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("REMOTE DISPLAY", systemImage: "display").font(.caption.monospaced().bold()).foregroundStyle(cyan)
            if ended {
                Text("Screen session ended.").font(.headline)
                Text("Re-enable sharing on the Mac to view it again.").font(.caption).foregroundStyle(muted)
                Button("View again") { ended = false }.disabled(access?.sharing != true)
            } else if access?.sharing == true {
                HStack {
                    Spacer()
                    Button("Zoom") { zoom = true }.buttonStyle(.bordered).disabled(client.screenFrame == nil)
                    Button("End session", role: .destructive) { confirmEnd = true }
                        .buttonStyle(.bordered)
                }
                if let frame = client.screenFrame, let image = UIImage(data: frame.jpeg) {
                    let ratio = CGFloat(frame.width) / CGFloat(max(1, frame.height))
                    GeometryReader { geo in
                        let width = min(geo.size.width, geo.size.height * ratio)
                        let height = width / ratio
                        Image(uiImage: image).resizable()
                            .frame(width: width, height: height)
                            .contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onEnded { gesture in
                                func normalized(_ p: CGPoint) -> CGPoint {
                                    CGPoint(x: min(1, max(0, p.x / max(1, width))),
                                            y: min(1, max(0, p.y / max(1, height))))
                                }
                                let a = normalized(gesture.startLocation), b = normalized(gesture.location)
                                cursor = b
                                let moved = hypot(gesture.translation.width, gesture.translation.height) > 8
                                send(ScreenInput(action: moved ? "drag" : rightClick ? "rightClick" : "click",
                                                 x: a.x, y: a.y, endX: b.x, endY: b.y))
                            })
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(height: min(340, max(100, UIScreen.main.bounds.width / ratio)))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .background(ink)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(line, lineWidth: 1))
                } else {
                    Text(client.screenError.isEmpty ? "Waiting for Mac display…" : client.screenError)
                        .font(.caption.monospaced()).foregroundStyle(muted)
                }
                if access?.control == true {
                    HStack {
                        Toggle("Right click", isOn: $rightClick).font(.caption)
                        Button("Scroll up") { send(ScreenInput(action: "scroll", x: cursor.x, y: cursor.y, key: "up")) }
                        Button("Scroll down") { send(ScreenInput(action: "scroll", x: cursor.x, y: cursor.y, key: "down")) }
                        Button { keyboard = true } label: { Image(systemName: "keyboard") }
                    }.buttonStyle(.bordered).tint(cyan)
                } else {
                    Text("View only · Enable remote mouse and keyboard on the Mac to interact.")
                        .font(.caption.monospaced()).foregroundStyle(muted)
                }
            } else {
                Text(access?.status ?? "Update MacScopeHost to enable screen sharing.")
                    .font(.caption.monospaced()).foregroundStyle(muted)
                Text("Enable Share main display in MacScopeHost.")
                    .font(.caption).foregroundStyle(muted)
            }
        }
        .task {
            client.screenViewing = true
            defer { client.screenViewing = false; client.screenFrame = nil; client.screenError = "" }
            while !Task.isCancelled {
                if !ended && client.connected && access?.sharing == true { client.send(Command("screenFrame")) }
                else { client.screenFrame = nil }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        .confirmationDialog("End screen sharing?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("End session", role: .destructive) {
                ended = true; client.screenFrame = nil
                client.send(Command("endScreen"))
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This stops screen sharing and remote controls on the Mac for all paired devices.")
        }
        .sheet(isPresented: $zoom) {
            NavigationStack {
                GeometryReader { geo in
                    ScrollView([.horizontal, .vertical]) {
                        if let frame = client.screenFrame, let image = UIImage(data: frame.jpeg) {
                            Image(uiImage: image).resizable().scaledToFit().frame(width: geo.size.width * 2)
                        }
                    }
                }
                .background(ink)
                .navigationTitle("Mac display").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { zoom = false } } }
            }.preferredColorScheme(.dark).presentationBackground(ink)
        }
        .sheet(isPresented: $keyboard) {
            NavigationStack {
                VStack(alignment: .leading, spacing: 14) {
                    TextField("Text to type on Mac", text: $typed, axis: .vertical)
                        .textFieldStyle(.roundedBorder)
                    Button("Send text") {
                        send(ScreenInput(action: "text", text: typed)); typed = ""; keyboard = false
                    }.buttonStyle(ScopePrimaryButtonStyle()).disabled(typed.isEmpty || typed.utf8.count > 2000)
                    HStack {
                        ForEach(["escape", "tab", "delete", "return"], id: \.self) { key in
                            Button(key.capitalized) { send(ScreenInput(action: "key", key: key)) }
                        }
                    }.buttonStyle(.bordered)
                    HStack {
                        ForEach(["copy", "paste", "selectAll", "save", "undo"], id: \.self) { key in
                            Button(key) { send(ScreenInput(action: "key", key: key)) }
                        }
                    }.buttonStyle(.bordered)
                    Button("Done") { keyboard = false }
                }.padding(20).navigationTitle("Mac keyboard").navigationBarTitleDisplayMode(.inline)
            }
            .preferredColorScheme(.dark)
            .presentationBackground(ink)
        }
    }
}
