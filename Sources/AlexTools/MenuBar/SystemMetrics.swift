import Foundation
import IOKit
import ThermalSensors

struct SystemMetrics: Equatable, Sendable {
    var cpu: Int?
    var gpu: Int?
    var cpuTemperature: Int?
    var gpuTemperature: Int?
    var usedMemory: UInt64?
    var totalMemory: UInt64?
    var pressure: MemoryPressure?

    enum MemoryPressure: Int32, Sendable {
        case normal = 1, warning = 2, critical = 4

        var title: String {
            switch self {
            case .normal: "Low"
            case .warning: "High"
            case .critical: "Crit"
            }
        }
    }
}

enum ProcessorReadings: String, CaseIterable, Identifiable {
    case usage, temperature, both

    var id: Self { self }
    var showsUsage: Bool { self != .temperature }
    var showsTemperature: Bool { self != .usage }

    var title: String {
        switch self {
        case .usage: "Загрузка"
        case .temperature: "Температура"
        case .both: "Оба"
        }
    }
}

enum MenuMetric: String, CaseIterable, Identifiable {
    case cpu, gpu, memory, memoryPressure

    var id: String { rawValue }
    var isProcessor: Bool { self == .cpu || self == .gpu }

    var title: String {
        switch self {
        case .cpu: "Процессор (CPU)"
        case .gpu: "Видеоядро (GPU)"
        case .memory: "Использовано памяти"
        case .memoryPressure: "Давление на память"
        }
    }

    var icon: String {
        switch self {
        case .cpu: "cpu"
        case .gpu: "display"
        case .memory: "memorychip"
        case .memoryPressure: "gauge.with.dots.needle.50percent"
        }
    }

    var shortTitle: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: "RAM"
        case .memoryPressure: "MEM"
        }
    }

    func reading(_ values: SystemMetrics, showing format: ProcessorReadings) -> String? {
        switch self {
        case .cpu, .gpu:
            let usage = usage(values).map { "\($0)%" }
            let temperature = temperature(values).map { "\($0) °C" }
            switch format {
            case .usage: return usage
            case .temperature: return temperature
            case .both:
                guard usage != nil || temperature != nil else { return nil }
                return "\(usage ?? "—%") · \(temperature ?? "— °C")"
            }
        case .memory:
            guard let used = values.usedMemory, let total = values.totalMemory else { return nil }
            let bytes = ByteCountFormatter.string(fromByteCount: Int64(used), countStyle: .memory)
            return bytes + " / " + ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .memory)
        case .memoryPressure: return values.pressure?.title
        }
    }

    func badgeReading(_ values: SystemMetrics, showing format: ProcessorReadings) -> String {
        switch self {
        case .cpu, .gpu:
            let usage = usage(values).map { "\($0)%" } ?? "—%"
            let temperature = temperature(values).map { "\($0)°" } ?? "—°"
            switch format {
            case .usage: return usage
            case .temperature: return temperature
            case .both: return "\(usage) \(temperature)"
            }
        case .memory:
            guard let used = values.usedMemory, let total = values.totalMemory, total > 0 else { return "—" }
            let percent = min(100, Double(used) / Double(total) * 100)
            return "\(Int(percent.rounded()))%"
        case .memoryPressure: return values.pressure?.title ?? "—"
        }
    }

    func isActive(_ values: SystemMetrics, showing format: ProcessorReadings) -> Bool {
        switch self {
        case .cpu, .gpu:
            return (format.showsUsage && (usage(values) ?? 0) >= 50) ||
                (format.showsTemperature && (temperature(values) ?? 0) >= 75)
        case .memory:
            guard let used = values.usedMemory, let total = values.totalMemory, total > 0 else { return false }
            return Double(used) / Double(total) >= 0.8
        case .memoryPressure: return values.pressure == .warning || values.pressure == .critical
        }
    }

    func activityDescription(showing format: ProcessorReadings) -> String {
        switch self {
        case .cpu, .gpu:
            switch format {
            case .usage: return "От 50% загрузки"
            case .temperature: return "От 75 °C"
            case .both: return "От 50% загрузки или от 75 °C"
            }
        case .memory: return "От 80% памяти"
        case .memoryPressure: return "При повышенном давлении"
        }
    }

    private func usage(_ values: SystemMetrics) -> Int? { self == .cpu ? values.cpu : values.gpu }
    private func temperature(_ values: SystemMetrics) -> Int? { self == .cpu ? values.cpuTemperature : values.gpuTemperature }
}

actor SystemMetricsSampler {
    private var previousCPU: [UInt32]?
    private var gpuSampler: OpaquePointer?
    private var triedGPUSampler = false
    private var connection: UInt32 = 0
    private var cpuSensors: [UInt32] = []
    private var gpuSensors: [UInt32] = []
    private var discoveredSensors = false

    deinit {
        ATGPUClose(gpuSampler)
        ATThermalClose(connection)
    }

    func sample() -> SystemMetrics {
        if !discoveredSensors { discoverSensors() }
        let memory = memoryUsage()
        return SystemMetrics(cpu: cpuUsage(), gpu: gpuUsage(),
                             cpuTemperature: peakTemperature(cpuSensors), gpuTemperature: peakTemperature(gpuSensors),
                             usedMemory: memory, totalMemory: ProcessInfo.processInfo.physicalMemory,
                             pressure: memoryPressure())
    }

    private func cpuUsage() -> Int? {
        var counters = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &counters) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let current = withUnsafeBytes(of: counters.cpu_ticks) { Array($0.bindMemory(to: UInt32.self)) }
        defer { previousCPU = current }
        guard let previousCPU else { return nil }
        let ticks = zip(current, previousCPU).map { UInt64($0 &- $1) }
        let total = ticks.reduce(0, +)
        return total == 0 ? nil : Int(((1 - Double(ticks[Int(CPU_STATE_IDLE)]) / Double(total)) * 100).rounded())
    }

    private func gpuUsage() -> Int? {
        #if arch(arm64)
        if !triedGPUSampler {
            gpuSampler = ATGPUOpen()
            triedGPUSampler = true
        }
        if let gpuSampler {
            let percent = ATGPUSample(gpuSampler)
            if (0...100).contains(percent) { return Int(percent.rounded()) }
        }
        #endif

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var usage: Int?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, nil, 0)?
                .takeRetainedValue() as? [String: Any]
            if let value = (stats?["Device Utilization %"] as? NSNumber)?.intValue, (0...100).contains(value) {
                usage = max(usage ?? 0, value)
            }
        }
        return usage
    }

    private func memoryUsage() -> UInt64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        let occupied = UInt64(stats.internal_page_count) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        let reclaimable = UInt64(stats.purgeable_count)
        return (occupied > reclaimable ? occupied - reclaimable : 0) * UInt64(vm_kernel_page_size)
    }

    private func memoryPressure() -> SystemMetrics.MemoryPressure? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return nil }
        return SystemMetrics.MemoryPressure(rawValue: level)
    }

    private func discoverSensors() {
        discoveredSensors = true
        connection = ATThermalOpen()
        guard connection != 0 else { return }
        var keys = [UInt32](repeating: 0, count: 2048)
        let count = ATThermalKeys(connection, &keys, keys.count)
        for key in keys.prefix(count) {
            let name = String(bytes: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: key >> $0) }, encoding: .ascii) ?? ""
            #if arch(arm64)
            if name.hasPrefix("Tp") || name.hasPrefix("Te") { cpuSensors.append(key) }
            #else
            if name.hasPrefix("TC") { cpuSensors.append(key) }
            #endif
            if name.hasPrefix("Tg") || name.hasPrefix("TG") { gpuSensors.append(key) }
        }
    }

    private func peakTemperature(_ keys: [UInt32]) -> Int? {
        keys.map { ATThermalRead(connection, $0) }.filter { (5...125).contains($0) }.max().map { Int($0.rounded()) }
    }
}
