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
    private let tabs = [("Monitor", "waveform.path"), ("Apps", "square.stack.3d.up"), ("Inbox", "bell.badge"), ("Link", "link")]
    var body: some View {
        ZStack {
            ink.ignoresSafeArea()
            GridBackground().ignoresSafeArea()
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.path.ecg").font(.system(size: 23, weight: .bold))
                        .foregroundStyle(cyan).frame(width: 42, height: 42).background(line.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("MacScope").font(.system(size: 23, weight: .bold, design: .rounded))
                        Text("SYSTEM TERMINAL / 01").font(.system(size: 9, weight: .semibold, design: .monospaced)).tracking(1).foregroundStyle(muted)
                    }
                    Spacer()
                    Text(client.demo ? "DEMO" : client.connected ? "LIVE" : "OFFLINE")
                        .font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(1)
                        .foregroundStyle(client.demo ? amber : client.connected ? lime : muted)
                        .padding(8).background((client.demo ? amber : lime).opacity(0.10), in: Capsule())
                }.padding(.horizontal, 20).padding(.vertical, 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        switch tab {
                        case 0: monitor
                        case 1: apps
                        case 2: inbox
                        default: link
                        }
                    }.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 20)
                }
                HStack(spacing: 0) {
                    ForEach(tabs.indices, id: \.self) { i in
                        Button { withAnimation(.easeInOut(duration: 0.2)) { tab = i } } label: {
                            VStack(spacing: 5) {
                                Image(systemName: tabs[i].1).font(.system(size: 19, weight: .semibold))
                                Text(tabs[i].0).font(.system(size: 10, weight: .semibold, design: .monospaced))
                            }.foregroundStyle(tab == i ? cyan : muted)
                            .frame(maxWidth: .infinity).padding(.vertical, 11)
                            .background(tab == i ? cyan.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }.padding(.horizontal, 14).padding(.top, 5).background(panel)
            }
            if !client.notice.isEmpty {
                VStack { Spacer(); Text(client.notice).font(.caption.monospaced()).padding(12).background(line, in: Capsule()).padding(.bottom, 74) }
            }
        }
        .alert("Manage app", isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            if let app = selected {
                Button("Quit") { client.send(Command("quit", pid: app.pid, bundle: app.bundle)); selected = nil }
                Button("Force quit", role: .destructive) { client.send(Command("forceQuit", pid: app.pid, bundle: app.bundle)); selected = nil }
            }
            Button("Cancel", role: .cancel) { selected = nil }
        } message: { Text("Choose how to close \(selected?.name ?? "this app"). Force quit may discard unsaved work.") }
        .sheet(item: $approval) { a in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        label("PERMISSION REQUEST", icon: "shield.lefthalf.filled", color: amber)
                        Text(a.provider).font(.title.bold())
                        Text(a.title).font(.headline)
                        Text(a.detail).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(14).background(panel, in: RoundedRectangle(cornerRadius: 12))
                        Button("Allow once") { decide(a, true) }.buttonStyle(.borderedProminent).tint(cyan)
                        Button("Deny", role: .destructive) { decide(a, false) }.buttonStyle(.bordered)
                    }.padding(20)
                }.background(ink).navigationTitle("Review request").navigationBarTitleDisplayMode(.inline)
            }.presentationDetents([.medium, .large])
        }
        .onChange(of: client.snapshot.approvals.map(\.id)) { old, new in
            guard !client.demo, approval == nil, let id = new.first(where: { !old.contains($0) }) else { return }
            approval = client.snapshot.approvals.first { $0.id == id }
        }
        .onAppear { key = client.savedKey(); client.browse() }
    }
    private func label(_ title: String, icon: String, color: Color = cyan) -> some View {
        Label(title, systemImage: icon).font(.system(size: 10, weight: .bold, design: .monospaced)).tracking(1.3).foregroundStyle(color)
    }
    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(panel, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(line, lineWidth: 1))
    }
    private var monitor: some View {
        let s = client.snapshot
        let mem = s.memoryTotal > 0 ? Double(s.memoryUsed) / Double(s.memoryTotal) * 100 : 0
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.host).font(.system(size: 28, weight: .bold, design: .rounded))
                    Text("HOST TELEMETRY").font(.system(size: 10, weight: .medium, design: .monospaced)).tracking(1.5).foregroundStyle(muted)
                }
                Spacer()
                Image(systemName: "desktopcomputer").font(.system(size: 24)).foregroundStyle(cyan)
            }
            card {
                HStack { label("CPU LOAD", icon: "cpu"); Spacer(); Text("●  STREAM").font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(lime) }
                HStack(alignment: .center, spacing: 18) {
                    ZStack {
                        Circle().stroke(line, lineWidth: 9)
                        Circle().trim(from: 0, to: max(0.001, s.cpu / 100))
                            .stroke(cyan, style: StrokeStyle(lineWidth: 9, lineCap: .round)).rotationEffect(.degrees(-90))
                            .shadow(color: cyan.opacity(0.4), radius: 5)
                        VStack(spacing: 0) {
                            Text("\(Int(s.cpu))").font(.system(size: 33, weight: .bold, design: .monospaced)).foregroundStyle(.white)
                            Text("PERCENT").font(.system(size: 8, weight: .bold, design: .monospaced)).foregroundStyle(muted)
                        }
                    }.frame(width: 112, height: 112)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("RECENT LOAD").font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(muted)
                        Sparkline(values: client.history, color: cyan).frame(height: 62)
                        Text("\(s.cores) logical cores").font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack(spacing: 10) {
                card {
                    label("MEMORY", icon: "memorychip", color: lime)
                    Text("\(Int(mem))%").font(.system(size: 26, weight: .bold, design: .monospaced))
                    ProgressView(value: min(100, mem), total: 100).tint(lime)
                    Text(String(format: "%.1f / %.0f GB", Double(s.memoryUsed)/1e9, Double(s.memoryTotal)/1e9))
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
                }
                card {
                    label("THERMAL", icon: "thermometer.medium", color: amber)
                    Text(s.temperature.map { String(format: "%.1f°", $0) } ?? s.thermal)
                        .font(.system(size: 24, weight: .bold, design: .monospaced)).minimumScaleFactor(0.6)
                    Text(s.temperature == nil ? "OS thermal state" : "CPU · Celsius")
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
                }
            }
            card {
                HStack { label("AI USAGE", icon: "sparkles"); Spacer(); Text("WINDOWS").font(.system(size: 9, design: .monospaced)).foregroundStyle(muted) }
                if s.usage.isEmpty { Text("No usage source connected.").font(.caption).foregroundStyle(muted) }
                ForEach(s.usage) { u in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack { Text("\(u.provider) · \(u.window)"); Spacer(); Text("\(Int(u.percent))%") }
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                        ProgressView(value: min(100, max(0, u.percent)), total: 100).tint(cyan)
                    }
                }
            }
            Button { tab = 2 } label: {
                HStack {
                    label("PERMISSION INBOX", icon: "shield.checkered", color: amber)
                    Spacer()
                    Text("\(s.approvals.count) pending").font(.system(size: 11, design: .monospaced)).foregroundStyle(muted)
                    Image(systemName: "chevron.right").foregroundStyle(muted)
                }.padding(15).background(panel, in: RoundedRectangle(cornerRadius: 15))
            }
        }
    }
    private var apps: some View {
        VStack(alignment: .leading, spacing: 12) {
            label("RUNNING APPLICATIONS", icon: "square.stack.3d.up")
            Text("Process explorer").font(.title.bold())
            TextField("Filter applications", text: $search).padding(12).background(panel, in: RoundedRectangle(cornerRadius: 12))
            ForEach(client.snapshot.processes.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { app in
                Button { selected = app } label: {
                    card {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(app.name).font(.headline).foregroundStyle(.white)
                                Text("PID \(app.pid) · \(Int(app.memoryMB)) MB").font(.system(size: 11, design: .monospaced)).foregroundStyle(muted)
                            }
                            Spacer()
                            Text(String(format: "%.1f%%", app.cpu)).font(.system(size: 13, weight: .bold, design: .monospaced)).foregroundStyle(cyan)
                            Image(systemName: "ellipsis").foregroundStyle(muted)
                        }
                    }
                }
            }
        }
    }
    private var inbox: some View {
        VStack(alignment: .leading, spacing: 12) {
            label("APPROVAL QUEUE", icon: "shield.checkered", color: amber)
            Text("Permission inbox").font(.title.bold())
            if client.snapshot.approvals.isEmpty { card { Text("All clear").font(.headline); Text("Connected tools can send requests here.").font(.caption).foregroundStyle(muted) } }
            ForEach(client.snapshot.approvals) { a in
                Button { approval = a } label: {
                    card {
                        label(a.provider.uppercased(), icon: "lock.shield", color: amber)
                        Text(a.title).font(.headline).foregroundStyle(.white)
                        Text("Review request →").font(.caption.monospaced()).foregroundStyle(cyan)
                    }
                }
            }
        }
    }
    private func decide(_ a: Approval, _ allow: Bool) {
        client.send(Command("decision", requestID: a.id, allow: allow)); approval = nil
    }
    private var link: some View {
        VStack(alignment: .leading, spacing: 12) {
            label("CONNECTION CONTROL", icon: "link")
            Text("Pair a Mac").font(.title.bold())
            card {
                Text("1  Run MacScope Host on your Mac.").font(.callout)
                Text("2  Copy its pairing key and paste it below.").font(.callout)
                SecureField("64-character pairing key", text: $key).font(.system(size: 12, design: .monospaced))
                    .textInputAutocapitalization(.never).autocorrectionDisabled().padding(10).background(ink, in: RoundedRectangle(cornerRadius: 8))
                Text("3  Select your Mac on the same network.").font(.callout)
                ForEach(client.hosts, id: \.self) { host in
                    Button { client.connect(host, key: key) } label: {
                        HStack { Image(systemName: "desktopcomputer"); Text(ScopeClient.name(host)); Spacer(); Image(systemName: "arrow.right") }.foregroundStyle(cyan)
                    }
                }
                if client.hosts.isEmpty { Text("Searching for Macs…").font(.caption.monospaced()).foregroundStyle(muted) }
                Text(client.status).font(.caption.monospaced()).foregroundStyle(muted)
            }
            Button("Return to demo") { client.preview() }.buttonStyle(.bordered)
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
