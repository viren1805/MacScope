import SwiftUI

private let ink = Color(red: 0.035, green: 0.055, blue: 0.075)
private let panel = Color(red: 0.065, green: 0.09, blue: 0.115)
private let line = Color(red: 0.14, green: 0.21, blue: 0.25)
private let cyan = Color(red: 0.24, green: 0.91, blue: 0.91)
private let lime = Color(red: 0.73, green: 0.95, blue: 0.40)
private let muted = Color(red: 0.53, green: 0.64, blue: 0.70)
private let amber = Color(red: 1, green: 0.69, blue: 0.33)

@main struct MacScopePhone: App {
    @StateObject private var client = ScopeClient()
    var body: some Scene { WindowGroup { Dashboard().environmentObject(client).preferredColorScheme(.dark) } }
}

struct Dashboard: View {
    @EnvironmentObject var client: ScopeClient
    @State private var tab = 0
    @State private var selected: AppProcess?
    @State private var approval: Approval?
    @State private var key = ""
    @State private var search = ""
    @State private var showAllProcesses = false
    @State private var sortByMemory = false
    private let tabs = [("Monitor", "waveform.path"), ("Hardware", "cpu"), ("Apps", "square.stack.3d.up"),
                        ("AI", "sparkles"), ("Inbox", "bell.badge"), ("Link", "link")]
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
                            Button("Allow once") { decide(a, true) }.buttonStyle(.borderedProminent).tint(cyan)
                            Button("Deny", role: .destructive) { decide(a, false) }.buttonStyle(.bordered)
                        }
                    }.padding(20)
                }.background(ink).navigationTitle("Review request").navigationBarTitleDisplayMode(.inline)
            }
        }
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
            ForEach(tabs.indices, id: \.self) { i in
                Button { withAnimation(.easeInOut(duration: 0.15)) { tab = i } } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tabs[i].1).font(.system(size: 17, weight: .semibold))
                        Text(tabs[i].0).font(.system(size: 9, weight: .semibold, design: .monospaced))
                    }.foregroundStyle(tab == i ? cyan : muted)
                        .frame(width: 57, height: 43)
                        .background(tab == i ? cyan.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
                }
            }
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
                    detail("Enable Claude usage in MacScopeHost, then use Claude Code.")
                }
            }
        }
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
                    ? "Enable Claude usage in MacScopeHost, then send a message in Claude Code."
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
    private func decide(_ a: Approval, _ allow: Bool) {
        client.send(Command("decision", requestID: a.id, allow: allow)); approval = nil
    }
    private var disconnected: some View {
        box {
            tag("CONNECTION REQUIRED", "link", amber)
            Text("Connect to your Mac").font(.title2.bold())
            detail("Run MacScopeHost on your Mac, then pair over the same local network.")
            Button("Open Link") { tab = 5 }.buttonStyle(.borderedProminent).tint(cyan)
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
                }
            }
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
