import SwiftUI
import AppKit

@main struct MacScopeHost: App {
    @StateObject private var bridge = Bridge()
    @State private var confirmClaude = false
    var body: some Scene {
        WindowGroup("MacScope Host") {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Image(systemName: "waveform.path.ecg").font(.system(size: 32, weight: .bold)).foregroundStyle(.cyan)
                    VStack(alignment: .leading) {
                        Text("MacScope Host").font(.title.bold())
                        Text("LOCAL SYSTEM BRIDGE").font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                Divider()
                LabeledContent("Network", value: bridge.status)
                LabeledContent("Connected devices", value: "\(bridge.clients)")
                if let s = bridge.latest {
                    LabeledContent("CPU", value: String(format: "%.1f%%", s.cpu))
                    LabeledContent("Thermal state", value: s.thermal)
                }
                LabeledContent("Temperature sensor", value: bridge.sensorStatus)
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
            }
            .padding(26).frame(minWidth: 420, minHeight: 360)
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
