import Foundation
import AppKit
import Darwin

final class Metrics {
    private var lastTicks: (UInt64, UInt64)?
    private var lastCPU = 0.0
    private var processStats: [Int32: (Double, Double)] = [:]
    private var processSamples: [ProcessSample] = []
    private var processRefreshRunning = false
    private func refreshProcesses() {
        guard !processRefreshRunning else { return }
        processRefreshRunning = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var stats: [Int32: (Double, Double)] = [:]
            var samples: [ProcessSample] = []
            let ps = Process(), pipe = Pipe()
            ps.executableURL = URL(fileURLWithPath: "/bin/ps")
            ps.arguments = ["-axo", "pid=,pcpu=,rss=,comm="]
            ps.standardOutput = pipe; ps.standardError = FileHandle.nullDevice
            if (try? ps.run()) != nil {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                ps.waitUntilExit()
                for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                    let parts = line.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
                    if parts.count == 4, let pid = Int32(parts[0]), let cpu = Double(parts[1]), let rss = Double(parts[2]) {
                        let memory = rss / 1024
                        stats[pid] = (cpu, memory)
                        samples.append(ProcessSample(pid: pid, name: URL(fileURLWithPath: String(parts[3])).lastPathComponent,
                                                     cpu: cpu, memoryMB: memory))
                    }
                }
            }
            let sorted = Array(samples.sorted { $0.cpu > $1.cpu }.prefix(4000))
            DispatchQueue.main.async {
                self?.processStats = stats; self?.processSamples = sorted; self?.processRefreshRunning = false
            }
        }
    }
    func sample() -> Snapshot {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &load) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            let t = load.cpu_ticks
            let busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3)
            let total = busy + UInt64(t.2)
            if let (b, a) = lastTicks, total > a, busy >= b {
                lastCPU = min(100, Double(busy - b) / Double(total - a) * 100)
            }
            lastTicks = (busy, total)
        }
        var vm = vm_statistics64()
        var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let vmResult = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &vmCount)
            }
        }
        let total = ProcessInfo.processInfo.physicalMemory
        let used = vmResult == KERN_SUCCESS ? min(total, (UInt64(vm.active_count) + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)) * UInt64(vm_kernel_page_size)) : 0
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "Nominal"
        case .fair: thermal = "Fair"
        case .serious: thermal = "Serious"
        case .critical: thermal = "Critical"
        @unknown default: thermal = "Unknown"
        }
        refreshProcesses()
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> AppProcess? in
            guard app.activationPolicy == .regular, let name = app.localizedName,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
            let (cpu, mem) = processStats[app.processIdentifier] ?? (0, 0)
            return AppProcess(pid: app.processIdentifier, name: name, bundle: app.bundleIdentifier ?? "", cpu: cpu, memoryMB: mem)
        }.sorted { $0.cpu > $1.cpu }
        var snapshot = Snapshot(host: Host.current().localizedName ?? "Mac", cpu: lastCPU, memoryUsed: used, memoryTotal: total,
                        thermal: thermal, temperature: nil, uptime: ProcessInfo.processInfo.systemUptime,
                        cores: ProcessInfo.processInfo.activeProcessorCount, processes: apps, approvals: [], usage: [], timestamp: Date())
        snapshot.allProcesses = processSamples
        snapshot.hardware = baseHardware()
        return snapshot
    }
    private var previousCoreTicks: [(UInt64, UInt64)] = []
    private func baseHardware() -> Hardware {
        var h = Hardware()
        h.coreLoads = coreLoads()
        h.chip = sysctlString("machdep.cpu.brand_string")
        h.os = ProcessInfo.processInfo.operatingSystemVersionString
        if let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
           let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacityForImportantUsage, free >= 0, free <= total {
            h.diskTotal = UInt64(total); h.diskUsed = UInt64(Int64(total) - free)
        }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            h.swapUsed = swap.xsu_used; h.swapTotal = swap.xsu_total
        }
        var pressure: Int32 = 0
        size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0) == 0 {
            h.memoryPressure = pressure >= 4 ? "Critical" : pressure >= 2 ? "Warning" : pressure == 1 ? "Normal" : nil
        }
        return h
    }
    private func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0, size < 4096 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(cString: bytes)
    }
    private func coreLoads() -> [Double] {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS,
              let info else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        var current: [(UInt64, UInt64)] = []
        for core in 0..<Int(count) {
            let offset = core * Int(CPU_STATE_MAX)
            func tick(_ state: Int32) -> UInt64 { UInt64(UInt32(bitPattern: info[offset + Int(state)])) }
            let busy = tick(CPU_STATE_USER) + tick(CPU_STATE_SYSTEM) + tick(CPU_STATE_NICE)
            current.append((busy, busy + tick(CPU_STATE_IDLE)))
        }
        defer { previousCoreTicks = current }
        guard previousCoreTicks.count == current.count else { return [] }
        return zip(current, previousCoreTicks).compactMap { now, old in
            guard now.1 > old.1, now.0 >= old.0 else { return nil }
            return min(100, Double(now.0 - old.0) / Double(now.1 - old.1) * 100)
        }
    }

}

// macmon is an optional, unprivileged Apple Silicon sensor source.
private struct MacmonReading: Decodable {
    struct Temperature: Decodable { var cpu_temp_avg: Double?; var gpu_temp_avg: Double? }
    struct Memory: Decodable {
        var ram_usage: UInt64?; var ram_total: UInt64?; var swap_usage: UInt64?; var swap_total: UInt64?
        var pressure_level: Int?; var pressure_percent: Double?
    }
    struct Tier: Decodable { var label: String; var freq_mhz: Double?; var active_ratio: Double? }
    struct Fan: Decodable { var rpm: Double? }
    var temp: Temperature?
    var memory: Memory?
    var cpu_tiers: [Tier]?
    var fans: [Fan]?
    var gpu_active_ratio: Double?
    var gpu_freq_mhz: Double?
    var cpu_power: Double?
    var gpu_power: Double?
    var ane_power: Double?
    var sys_power: Double?
    var disk_read: Double?
    var disk_write: Double?
    var net_in: Double?
    var net_out: Double?
    var battery_percent: Double?
    var battery_charging: Bool?
    var battery_plugged: Bool?
    var battery_cycles: Int?
    var disk_total: UInt64?
    var disk_free: UInt64?

    func apply(to h: inout Hardware) {
        h.tiers = (cpu_tiers ?? []).map {
            CoreTier(label: $0.label, frequencyMHz: $0.freq_mhz, activePercent: $0.active_ratio.map { $0 * 100 })
        }
        h.gpuPercent = gpu_active_ratio.map { $0 * 100 }
        h.gpuFrequency = gpu_freq_mhz
        h.gpuTemperature = temp?.gpu_temp_avg
        h.cpuPower = cpu_power; h.gpuPower = gpu_power; h.neuralPower = ane_power; h.systemPower = sys_power
        h.fanRPM = (fans ?? []).compactMap(\.rpm)
        h.ramUsed = memory?.ram_usage; h.ramTotal = memory?.ram_total
        h.swapUsed = memory?.swap_usage ?? h.swapUsed
        h.swapTotal = memory?.swap_total ?? h.swapTotal
        h.pressurePercent = memory?.pressure_percent
        if let level = memory?.pressure_level {
            h.memoryPressure = ["Normal", "Warning", "Critical"][min(2, max(0, level))]
        }
        h.diskRead = disk_read; h.diskWrite = disk_write
        h.networkIn = net_in; h.networkOut = net_out
        if let total = disk_total, let free = disk_free, free <= total {
            h.diskTotal = total; h.diskUsed = total - free
        }
        h.batteryPercent = battery_percent; h.batteryCharging = battery_charging
        h.batteryPlugged = battery_plugged; h.batteryCycles = battery_cycles
        h.sensorStatus = "macmon live"
    }
    var cpuTemperature: Double? { temp?.cpu_temp_avg }
}

final class SensorReader {
    var onReading: ((Data) -> Void)?
    var onStatus: ((String) -> Void)?
    private var process: Process?
    private var lastAttempt = Date.distantPast
    private var lastOutput = Date.distantPast
    private let io = DispatchQueue(label: "MacScope.sensor")
    private var pending = Data()
    private var path: String? {
        ["/opt/homebrew/bin/macmon", "/usr/local/bin/macmon"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    // Called from the main thread. Retry after failures without starting overlapping processes.
    func ensureRunning() {
        if let process {
            if Date().timeIntervalSince(lastOutput) > 15, process.isRunning {
                onStatus?("Restarting stalled sensor")
                process.terminate()
            }
            return
        }
        guard Date().timeIntervalSince(lastAttempt) > 15 else { return }
        lastAttempt = Date()
        lastOutput = Date()
        guard let path else { onStatus?("macmon not installed"); return }
        let p = Process()
        let output = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["pipe", "-s", "0", "-i", "2000"]
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let bytes = handle.availableData
            guard !bytes.isEmpty else { handle.readabilityHandler = nil; return }
            self?.io.async { [weak self] in
                guard let self else { return }
                self.pending.append(bytes)
                if self.pending.count > 1_048_576 { self.pending.removeAll(); return }
                while let newline = self.pending.firstIndex(of: 10) {
                    let line = Data(self.pending[..<newline])
                    self.pending.removeSubrange(...newline)
                    DispatchQueue.main.async {
                        self.lastOutput = Date()
                        self.onReading?(line)
                    }
                }
            }
        }
        p.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                self?.process = nil
                self?.onStatus?("Sensor stopped")
            }
        }
        do {
            try p.run(); process = p
            onStatus?("Starting sensors")
        } catch { onStatus?("Sensor could not start") }
    }
    deinit { if let process, process.isRunning { process.terminate() } }
}

// Keep decoding here so the sensor's evolving JSON format stays off the wire.
func decodeSensor(_ data: Data) -> (Hardware, Double?)? {
    guard let r = try? JSONDecoder().decode(MacmonReading.self, from: data) else { return nil }
    var hardware = Hardware()
    r.apply(to: &hardware)
    return (hardware, r.cpuTemperature)
}

// Ask the installed Codex app-server for its own account limits. Only usage windows
// are retained; account identifiers and credentials are never sent to the phone.
final class CodexUsageReader {
    private var busy = false
    private var lastAttempt = Date.distantPast
    func reset() { lastAttempt = .distantPast }
    func refresh(completion: @escaping ([Usage], String) -> Void) {
        guard !busy, Date().timeIntervalSince(lastAttempt) > 300 else { return }
        busy = true; lastAttempt = Date()
        let candidates = [
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        ]
        guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            busy = false; completion([], "Codex CLI not found"); return
        }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Self.query(path)
            DispatchQueue.main.async {
                self?.busy = false
                completion(result.0, result.1)
            }
        }
    }
    private static func query(_ path: String) -> ([Usage], String) {
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["app-server", "--stdio"]
        process.standardInput = input; process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return ([], "Codex could not start") }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 25, execute: timeout)
        defer {
            timeout.cancel()
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
        }
        func send(_ object: [String: Any]) -> Bool {
            guard var data = try? JSONSerialization.data(withJSONObject: object) else { return false }
            data.append(10)
            do { try input.fileHandleForWriting.write(contentsOf: data); return true } catch { return false }
        }
        var buffer = Data()
        func response(_ id: Int) -> [String: Any]? {
            while true {
                while let newline = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
                    if let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                       object["id"] as? Int == id { return object }
                }
                let bytes = output.fileHandleForReading.availableData
                guard !bytes.isEmpty, buffer.count + bytes.count < 1_048_576 else { return nil }
                buffer.append(bytes)
            }
        }
        guard send(["id": 1, "method": "initialize", "params": [
            "clientInfo": ["name": "macscope", "title": "MacScope", "version": "1.0"]
        ]]), response(1)?["result"] != nil,
              send(["method": "initialized"]),
              send(["id": 2, "method": "account/rateLimits/read", "params": [:]]),
              let result = response(2)?["result"] as? [String: Any],
              let limits = result["rateLimits"] as? [String: Any] else {
            return ([], "Codex usage unavailable")
        }
        var usage: [Usage] = []
        for key in ["primary", "secondary"] {
            guard let window = limits[key] as? [String: Any],
                  let percent = window["usedPercent"] as? Double,
                  percent.isFinite, (0...100).contains(percent) else { continue }
            let minutes = window["windowDurationMins"] as? Int
            let name: String
            switch minutes {
            case 300: name = "5 hour"
            case 10080: name = "Weekly"
            case .some(let n): name = "\(n) min"
            case .none: name = key.capitalized
            }
            let reset = (window["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) }
            usage.append(Usage(provider: "Codex", window: name, percent: percent, resets: reset, updated: Date()))
        }
        return (usage, usage.isEmpty ? "No Codex limits available" : "Codex usage live")
    }
}
