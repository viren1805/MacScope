import Foundation
import AppKit
import Darwin

final class Metrics {
    private var lastTicks: (UInt64, UInt64)?
    private var lastCPU = 0.0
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
        var stats: [Int32: (Double, Double)] = [:]
        let ps = Process()
        let pipe = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,pcpu=,rss="]
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        if (try? ps.run()) != nil {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            ps.waitUntilExit()
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                let parts = line.split(whereSeparator: { $0.isWhitespace })
                if parts.count == 3, let pid = Int32(parts[0]), let cpu = Double(parts[1]), let rss = Double(parts[2]) {
                    stats[pid] = (cpu, rss / 1024)
                }
            }
        }
        let apps = NSWorkspace.shared.runningApplications.compactMap { app -> AppProcess? in
            guard app.activationPolicy == .regular, let name = app.localizedName,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
            let (cpu, mem) = stats[app.processIdentifier] ?? (0, 0)
            return AppProcess(pid: app.processIdentifier, name: name, bundle: app.bundleIdentifier ?? "", cpu: cpu, memoryMB: mem)
        }.sorted { $0.cpu > $1.cpu }
        return Snapshot(host: Host.current().localizedName ?? "Mac", cpu: lastCPU, memoryUsed: used, memoryTotal: total,
                        thermal: thermal, temperature: nil, uptime: ProcessInfo.processInfo.systemUptime,
                        cores: ProcessInfo.processInfo.activeProcessorCount, processes: apps, approvals: [], usage: [], timestamp: Date())
    }
}
