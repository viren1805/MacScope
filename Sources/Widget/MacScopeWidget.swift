import SwiftUI
import WidgetKit

private struct Reading: TimelineEntry {
    let date: Date
    let host: String
    let cpu: Double?
    let memory: Double?
    let temperature: Double?
}

private struct ReadingProvider: TimelineProvider {
    func placeholder(in context: Context) -> Reading {
        Reading(date: .now, host: "MacScope", cpu: nil, memory: nil, temperature: nil)
    }
    private func reading() -> Reading {
        guard let data = UserDefaults(suiteName: "group.dev.macscope.shared")?.dictionary(forKey: "reading"),
              let date = data["updated"] as? Date else {
            return Reading(date: .now, host: "MacScope", cpu: nil, memory: nil, temperature: nil)
        }
        let used = (data["memoryUsed"] as? NSNumber)?.doubleValue
        let total = (data["memoryTotal"] as? NSNumber)?.doubleValue
        let memory = used.flatMap { u in total.flatMap { $0 > 0 ? u / $0 * 100 : nil } }
        return Reading(date: date, host: data["host"] as? String ?? "Mac",
                       cpu: data["cpu"] as? Double, memory: memory, temperature: data["temperature"] as? Double)
    }
    func getSnapshot(in context: Context, completion: @escaping (Reading) -> Void) { completion(reading()) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Reading>) -> Void) {
        completion(Timeline(entries: [reading()], policy: .after(Date().addingTimeInterval(900))))
    }
}

private struct ScopeWidgetView: View {
    let entry: Reading
    @Environment(\.widgetFamily) private var family
    private let accent = Color(red: 0.24, green: 0.91, blue: 0.91)
    private func metric(_ name: String, _ value: Double?, suffix: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption2.monospaced()).foregroundStyle(accent)
            Text(value.map { String(format: "%.0f%@", $0, suffix) } ?? "—")
                .font(.title3.monospaced().bold()).foregroundStyle(.white)
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("MacScope", systemImage: "waveform.path.ecg").font(.caption.bold()).foregroundStyle(accent)
            if family == .systemSmall {
                metric("CPU", entry.cpu, suffix: "%")
                metric("MEMORY", entry.memory, suffix: "%")
            } else {
                Text(entry.host).font(.caption).foregroundStyle(.white).lineLimit(1)
                HStack {
                    metric("CPU", entry.cpu, suffix: "%")
                    Spacer()
                    metric("MEMORY", entry.memory, suffix: "%")
                    Spacer()
                    metric("TEMP", entry.temperature, suffix: "°C")
                }
            }
            if entry.cpu != nil {
                Text(entry.date, style: .relative).font(.caption2).foregroundStyle(.secondary)
            } else { Text("Open MacScope to connect").font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerBackground(for: .widget) { Color(red: 0.035, green: 0.055, blue: 0.075) }
        .environment(\.colorScheme, .dark)
    }
}

@main struct MacScopeWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "MacScopeStatus", provider: ReadingProvider()) { entry in
            ScopeWidgetView(entry: entry)
        }
        .configurationDisplayName("MacScope Status")
        .description("Last received CPU, memory and temperature readings from your Mac.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
