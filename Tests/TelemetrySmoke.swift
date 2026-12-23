import Foundation

@main struct TelemetrySmoke {
    static func main() {
        let metrics = Metrics()
        _ = metrics.sample()
        let reader = SensorReader()
        var reading: (Hardware, Double?)?
        var status = ""
        reader.onReading = { reading = decodeSensor($0) }
        reader.onStatus = { status = $0 }
        reader.ensureRunning()
        let deadline = Date().addingTimeInterval(12)
        while reading == nil && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        let snapshot = metrics.sample()
        guard snapshot.memoryTotal > 0, let base = snapshot.hardware, !base.coreLoads.isEmpty else {
            fputs("Native telemetry unavailable\n", stderr); exit(1)
        }
        guard let (sensor, temp) = reading else {
            fputs("macmon reading unavailable: \(status)\n", stderr); exit(1)
        }
        print("Native CPU cores: \(base.coreLoads.count)")
        print("Memory bytes: \(snapshot.memoryUsed) / \(snapshot.memoryTotal)")
        print("CPU temperature: \(temp.map { String(format: "%.1f°C", $0) } ?? "unavailable")")
        print("GPU active: \(sensor.gpuPercent.map { String(format: "%.1f%%", $0) } ?? "unavailable")")
        print("Sensor source: \(sensor.sensorStatus ?? "unknown")")
        withExtendedLifetime(reader) {}
    }
}
