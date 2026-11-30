import AppKit

@main
struct MetricConditionsTests {
    static func main() throws {
        let usage = MetricSignal.processorUsage.defaultThresholds
        precondition(usage.severity(at: nil) == nil)
        precondition(usage.severity(at: 49) == nil)
        precondition(usage.severity(at: 50) == .normal)
        precondition(usage.severity(at: 75) == .warning)
        precondition(usage.severity(at: 90) == .critical)

        let warmGPU = SystemMetrics(gpu: 24, gpuTemperature: 87)
        precondition(MenuMetric.gpu.severity(warmGPU, showing: .usage, thresholds: [:]) == nil)
        precondition(MenuMetric.gpu.severity(warmGPU, showing: .temperature, thresholds: [:]) == .warning)
        precondition(MenuMetric.gpu.severity(warmGPU, showing: .both, thresholds: [:]) == .warning)
        let busyCPU = SystemMetrics(cpu: 95, cpuTemperature: 76)
        precondition(MenuMetric.cpu.severity(busyCPU, showing: .both, thresholds: [:]) == .critical)
        precondition(MenuMetric.cpu.severity(busyCPU, showing: .temperature, thresholds: [:]) == .normal)

        var changed = usage
        changed.set(98, at: .normal, for: .processorUsage)
        precondition(changed == .init(show: 98, warning: 98, critical: 98))
        changed.set(62, at: .warning, for: .processorUsage)
        precondition(changed == .init(show: 62, warning: 62, critical: 98))
        changed.set(105, at: .critical, for: .processorUsage)
        precondition(changed.critical == 100)
        precondition(MenuMetric.gpu.severity(SystemMetrics(gpu: 55), showing: .both,
                                             thresholds: [.processorUsage: changed]) == nil)

        let memory = SystemMetrics(usedMemory: 46, totalMemory: 48)
        precondition(MenuMetric.memory.badgeReading(memory, showing: .both) == "96%")
        precondition(MenuMetric.memory.severity(memory, showing: .both, thresholds: [:]) == .critical)
        precondition(MenuMetric.memory.severity(SystemMetrics(usedMemory: 46, totalMemory: 0),
                                                showing: .both, thresholds: [:]) == nil)
        let pressure = MetricSignal.memoryPressure.defaultThresholds
        precondition(pressure.severity(at: 1) == nil)
        precondition(pressure.severity(at: 2) == .warning)
        precondition(pressure.severity(at: 4) == .critical)
        var pressureFromLow = pressure
        pressureFromLow.set(1, at: .normal, for: .memoryPressure)
        precondition(MenuMetric.memoryPressure.severity(SystemMetrics(pressure: .normal), showing: .both,
                                                        thresholds: [.memoryPressure: pressureFromLow]) == .normal)

        let stored: [MenuMetric: [MetricSignal: MetricThresholds]] = [
            .gpu: [.processorUsage: changed],
            .memoryPressure: [.memoryPressure: pressureFromLow]
        ]
        let encoded = try PropertyListEncoder().encode(stored)
        let restored = try PropertyListDecoder().decode(type(of: stored), from: encoded)
        precondition(restored == stored)
        precondition(StatusVisibility(rawValue: "active") == .active)

        let normal = MetricBadge(metric: .cpu, format: .both, reading: "59% 70°")
        let yellow = MetricBadge(metric: .gpu, format: .both, reading: "77% 54°", severity: .warning)
        let red = MetricBadge(metric: .memory, format: .both, reading: "98%", severity: .critical)
        precondition(MetricBadge.image(for: [normal]).isTemplate)
        let colored = MetricBadge.image(for: [normal, yellow, red], darkAppearance: true)
        precondition(!colored.isTemplate)
        precondition(colored.size.width == normal.width + yellow.width + red.width + 2 * MetricBadge.spacing)

        print("PASS metric visibility and severity, processor display formats, RAM and pressure thresholds, saved rules and badge colors")
        checkProcessNames()
    }

    private static func checkProcessNames() {
        guard let creator = GPUProcessCreator("pid 414, WindowServer") else { preconditionFailure("Missing GPU owner") }
        precondition(creator.pid == 414 && creator.name == "WindowServer")
        precondition(GPUProcessCreator("pid 414")?.name == nil)
        precondition(GPUProcessCreator("pid 414, Browser Helper (GPU)")?.name == "Browser Helper (GPU)")
        precondition(GPUProcessCreator("pid unknown, WindowServer") == nil)

        var names = MetricProcessNames()
        let windowServer = names.resolve(pid: creator.pid, generation: 1, reportedName: creator.name)
        precondition(windowServer.title == "WindowServer")
        precondition(windowServer.help.contains("PID 414") && windowServer.help.contains("дисплее"))
        precondition(names.resolve(pid: creator.pid, generation: 1, reportedName: nil).title == "WindowServer")
        precondition(names.resolve(pid: creator.pid, generation: 2, reportedName: "Finder").title == "Finder")
        precondition(MetricProcessName(pid: 0, name: "kernel_task").help.contains("перегрева"))

        let local = names.resolve(pid: getpid(), generation: 3, reportedName: nil)
        precondition(local.title == "MetricConditionsTests")
        print("PASS GPU owner names, process name lookup, cached identities and explanatory hints")
    }
}
