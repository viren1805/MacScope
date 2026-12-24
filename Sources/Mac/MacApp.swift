import SwiftUI
import AppKit

private let hostInk = Color(red: 0.035, green: 0.055, blue: 0.075)
private let hostPanel = Color(red: 0.065, green: 0.09, blue: 0.115)
private let hostLine = Color(red: 0.14, green: 0.21, blue: 0.25)
private let hostAccent = Color(red: 0.24, green: 0.91, blue: 0.91)

private struct HostPanel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(hostPanel, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(hostLine, lineWidth: 1))
    }
}

@main struct MacScopeHost: App {
    @StateObject private var bridge = Bridge()
    @State private var confirmClaude = false
    var body: some Scene {
        WindowGroup("MacScope Host") {
            ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Image(systemName: "waveform.path.ecg").font(.system(size: 32, weight: .bold)).foregroundStyle(hostAccent)
                    VStack(alignment: .leading) {
                        Text("MacScope Host").font(.title.bold())
                        Text("LOCAL SYSTEM BRIDGE").font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("SYSTEM STATUS").font(.caption.monospaced().bold()).foregroundStyle(hostAccent)
                    LabeledContent("Network", value: bridge.status)
                    LabeledContent("Connected devices", value: "\(bridge.clients)")
                    if let s = bridge.latest {
                        LabeledContent("CPU", value: String(format: "%.1f%%", s.cpu))
                        LabeledContent("Thermal state", value: s.thermal)
                    }
                    LabeledContent("Temperature sensor", value: bridge.sensorStatus)
                }.modifier(HostPanel())
                VStack(alignment: .leading, spacing: 12) {
                    Text("AI USAGE").font(.caption.monospaced().bold()).foregroundStyle(hostAccent)
                    Toggle("Read Codex account usage", isOn: $bridge.codexUsageEnabled)
                    LabeledContent("Codex", value: bridge.codexUsageEnabled ? bridge.codexStatus : "Disabled")
                    LabeledContent("Claude Code", value: bridge.claudeConfigured
                        ? (bridge.hasClaudeUsage ? "Usage received" : "Waiting for usage") : "Setup off")
                    Button(bridge.claudeConfigured ? "Disable Claude usage" : "Enable Claude usage") {
                        confirmClaude = true
                    }
                    if !bridge.claudeMessage.isEmpty {
                        Text(bridge.claudeMessage).font(.caption).foregroundStyle(.secondary)
                    }
                }.modifier(HostPanel())
                VStack(alignment: .leading, spacing: 12) {
                    AgentSettings(agents: bridge.agents)
                    Toggle("Allow paired devices to access project Git and files", isOn: $bridge.projectToolsEnabled)
                        .disabled(bridge.agents.project == nil)
                    Text("Choose a project above. Uploads create new files. Transfers are limited to 500 KB.")
                        .font(.caption).foregroundStyle(.secondary)
                }.modifier(HostPanel())
                VStack(alignment: .leading, spacing: 12) {
                    Text("Screen sharing").font(.headline)
                    Toggle("Share main display with paired devices", isOn: Binding(
                        get: { bridge.screenSharing }, set: { bridge.setScreenSharing($0) }))
                    Toggle("Allow remote mouse and keyboard", isOn: Binding(
                        get: { bridge.screenControl }, set: { bridge.setScreenControl($0) }))
                        .disabled(!bridge.screenSharing)
                    Text(bridge.screenStatus).font(.caption).foregroundStyle(.secondary)
                    Text("Screen sharing can reveal private windows. Control allows clicks and typing on this Mac.")
                        .font(.caption).foregroundStyle(.secondary)
                }.modifier(HostPanel())
                VStack(alignment: .leading, spacing: 12) {
                    Text("Mac Siri").font(.headline)
                    Text("Allow paired devices to open the Siri app on this Mac. Siri must be enabled in System Settings.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Allow paired devices to open Siri", isOn: Binding(
                        get: { bridge.siriEnabled }, set: { bridge.setSiriAccess($0) }))
                    Text(bridge.siriStatus).font(.caption.monospaced()).foregroundStyle(.secondary)
                }.modifier(HostPanel())
                VStack(alignment: .leading, spacing: 12) {
                    Text("Remote access").font(.headline)
                    Text("Connect through Tailscale using your Mac’s Tailscale IPv4 address.")
                        .font(.caption).foregroundStyle(.secondary)
                    TextField("100.x.y.z", text: $bridge.remoteIP)
                        .textFieldStyle(.roundedBorder).disabled(bridge.remoteEnabled)
                    Button(bridge.remoteEnabled ? "Disable remote access" : "Enable remote access") {
                        if bridge.remoteEnabled { bridge.disableRemote() } else { bridge.enableRemote() }
                    }
                    Text(bridge.remoteStatus).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Text("Pair your iPhone").font(.headline)
                    Text("Copy this key into MacScope on your iPhone. Keep it private.")
                        .font(.callout).foregroundStyle(.secondary)
                    HStack {
                        Button("Copy pairing key") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(bridge.pairingKey, forType: .string)
                        }.buttonStyle(.borderedProminent)
                        Button("Rotate key") { bridge.rotateKey() }
                    }
                    Text("Keep this app running while connected. AI integrations are opt-in.")
                        .font(.caption).foregroundStyle(.secondary)
                }.modifier(HostPanel())
            }
            .padding(26).frame(minWidth: 420, minHeight: 360)
            }
            .background(hostInk)
            .scrollContentBackground(.hidden)
            .preferredColorScheme(.dark)
            .tint(hostAccent)
            .onAppear { bridge.start() }
            .alert(bridge.claudeConfigured ? "Disable Claude usage?" : "Enable Claude usage?", isPresented: $confirmClaude) {
                Button(bridge.claudeConfigured ? "Restore status line" : "Enable") {
                    bridge.configureClaude(enabled: !bridge.claudeConfigured)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(bridge.claudeConfigured
                    ? "Restore the previous Claude Code status line in your user settings."
                    : "MacScope will update ~/.claude/settings.json and preserve your existing status line. Claude Code will send reported usage to the local MacScope host.")
            }
        }
        .windowResizability(.contentSize)
    }
}

private struct AgentSettings: View {
    @ObservedObject var agents: AgentController
    @State private var confirmActivity = false
    var body: some View {
        Text("Agent workspace").font(.headline)
        Toggle("Share recent Claude and Codex activity", isOn: Binding(
            get: { agents.activityEnabled }, set: { if $0 { confirmActivity = true } else { agents.setActivity(false) } }))
        Text("Activity previews may contain prompts and code. Shared with paired devices.")
            .font(.caption).foregroundStyle(.secondary)
        Button("Choose Codex project folder…") { agents.chooseProject() }
        if let project = agents.project { Text(project).font(.caption.monospaced()).textSelection(.enabled) }
        Toggle("Allow phone to start Codex tasks", isOn: Binding(
            get: { agents.tasksEnabled }, set: { agents.setTasks($0) }))
            .disabled(agents.project == nil)
        Toggle("Allow phone to start Claude tasks", isOn: Binding(
            get: { agents.claudeTasksEnabled }, set: { agents.setClaudeTasks($0) }))
            .disabled(agents.project == nil)
        Text("Claude runs with accept edits permission mode in the selected project.")
            .font(.caption).foregroundStyle(.secondary)
        .alert("Share agent activity?", isPresented: $confirmActivity) {
            Button("Enable sharing") { agents.setActivity(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("MacScope will read recent local Claude Code and Codex session previews and send them to paired devices.")
        }
    }
}
