import Darwin
import Foundation
import IOKit

struct MetricProcess: Identifiable, Sendable {
    let id: pid_t
    let name: MetricProcessName
    let value: String
}

struct MetricDetails: Sendable {
    var cores: [Int?] = []
    var processes: [MetricProcess] = []
    var reading = false
    var available = true
}

actor MetricDetailsSampler {
    private struct ProcessCounters {
        let start: UInt64
        let cpu: UInt64
        let memory: UInt64
    }

    private struct GPUCounters {
        let creator: GPUProcessCreator
        let time: UInt64
    }

    private struct GPUScore {
        var value: Double
        var generation: UInt64
        var reportedName: String? = nil
    }

    private var previousProcesses: [pid_t: ProcessCounters]?
    private var previousGPU: [UInt64: GPUCounters]?
    private var previousCores: [[UInt32]]?
    private var previousTimestamp: TimeInterval?
    private var processNames = MetricProcessNames()

    func sample(_ metric: MenuMetric) -> MetricDetails {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = previousTimestamp.map { max(now - $0, 0.001) }
        defer { previousTimestamp = now }
        switch metric {
        case .cpu:
            let current = processCounters()
            let cores = coreUsage()
            defer { previousProcesses = current }
            guard let previousProcesses, let elapsed else { return MetricDetails(cores: cores, reading: true) }
            let scores = current.compactMap { pid, counters -> (pid_t, Double)? in
                guard let previous = previousProcesses[pid], counters.start == previous.start,
                      counters.cpu > previous.cpu else { return nil }
                return (pid, Double(counters.cpu - previous.cpu) / elapsed / 10_000_000)
            }
            let processes = top(scores, identity: { (current[$0]?.start ?? 0, nil) }) {
                String(format: "%.1f%%", $0)
            }
            return MetricDetails(cores: cores, processes: processes)
        case .gpu:
            guard let current = gpuCounters() else { return MetricDetails(available: false) }
            defer { previousGPU = current }
            guard let previousGPU, let elapsed else { return MetricDetails(reading: true) }
            var scores: [pid_t: GPUScore] = [:]
            for (id, client) in current {
                let pid = client.creator.pid
                guard let previous = previousGPU[id], previous.creator.pid == pid, client.time > previous.time else { continue }
                var score = scores[pid] ?? GPUScore(value: 0, generation: id)
                score.value += Double(client.time - previous.time) / elapsed / 1_000_000
                if id < score.generation {
                    score.generation = id
                    score.reportedName = client.creator.name ?? score.reportedName
                } else if score.reportedName == nil {
                    score.reportedName = client.creator.name
                }
                scores[pid] = score
            }
            let processes = top(scores.map { ($0.key, $0.value.value) }, identity: { pid in
                (scores[pid]?.generation ?? 0, scores[pid]?.reportedName)
            }) {
                String(format: "%.1f мс/с", $0)
            }
            return MetricDetails(processes: processes)
        case .memory, .memoryPressure:
            let current = processCounters()
            let scores = current.compactMap { pid, counters -> (pid_t, Double)? in
                counters.memory > 0 ? (pid, Double(counters.memory)) : nil
            }
            let processes = top(scores, identity: { (current[$0]?.start ?? 0, nil) }) {
                ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory)
            }
            return MetricDetails(processes: processes)
        }
    }

    private func top(_ scores: [(pid_t, Double)], identity: (pid_t) -> (UInt64, String?),
                     format: (Double) -> String) -> [MetricProcess] {
        scores.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }.prefix(5).map { pid, score in
            let (generation, reportedName) = identity(pid)
            let name = processNames.resolve(pid: pid, generation: generation, reportedName: reportedName)
            return MetricProcess(id: pid, name: name, value: format(score))
        }
    }

    private func processCounters() -> [pid_t: ProcessCounters] {
        let capacity = Int(proc_listallpids(nil, 0)) + 128
        guard capacity > 128 else { return [:] }
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard count > 0 else { return [:] }

        var results: [pid_t: ProcessCounters] = [:]
        for pid in pids.prefix(Int(count)) where pid > 0 {
            var info = rusage_info_v4()
            let result = withUnsafeMutablePointer(to: &info) { data in
                data.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            }
            if result == 0 {
                results[pid] = ProcessCounters(start: info.ri_proc_start_abstime,
                                              cpu: info.ri_user_time &+ info.ri_system_time,
                                              memory: info.ri_phys_footprint)
            }
        }
        return results
    }

    private func coreUsage() -> [Int?] {
        var cores: natural_t = 0
        var count: mach_msg_type_number_t = 0
        var buffer: processor_info_array_t?
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &buffer, &count) == KERN_SUCCESS,
              let buffer else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: buffer)),
                          vm_size_t(Int(count) * MemoryLayout<integer_t>.stride))
        }
        let states = Int(CPU_STATE_MAX)
        guard Int(cores) * states <= Int(count) else { return [] }
        let current = (0..<Int(cores)).map { core in
            (0..<states).map { UInt32(bitPattern: buffer[core * states + $0]) }
        }
        defer { previousCores = current }
        guard let previousCores, previousCores.count == current.count else { return current.map { _ in nil } }
        return zip(current, previousCores).map { load, previous in
            let ticks = zip(load, previous).map { UInt64($0 &- $1) }
            let total = ticks.reduce(0, +)
            guard total > 0 else { return nil }
            let busy = total - ticks[Int(CPU_STATE_IDLE)]
            return Int((Double(busy) / Double(total) * 100).rounded())
        }
    }

    private func gpuCounters() -> [UInt64: GPUCounters]? {
        #if arch(arm64)
        var devices: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"), &devices) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(devices) }
        var results: [UInt64: GPUCounters] = [:]
        while case let device = IOIteratorNext(devices), device != 0 {
            defer { IOObjectRelease(device) }
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(device, kIOServicePlane, &children) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(children) }
            while case let client = IOIteratorNext(children), client != 0 {
                defer { IOObjectRelease(client) }
                var id: UInt64 = 0
                guard IOObjectConformsTo(client, "AGXDeviceUserClient") != 0,
                      IORegistryEntryGetRegistryEntryID(client, &id) == KERN_SUCCESS,
                      let creator = previousGPU?[id]?.creator ?? gpuCreator(client),
                      let time = gpuTime(client) else { continue }
                results[id] = GPUCounters(creator: creator, time: time)
            }
        }
        return results.isEmpty ? nil : results
        #else
        return nil
        #endif
    }

    private func gpuCreator(_ client: io_registry_entry_t) -> GPUProcessCreator? {
        let creator = IORegistryEntryCreateCFProperty(client, "IOUserClientCreator" as CFString, nil, 0)?
            .takeRetainedValue() as? String
        return creator.flatMap(GPUProcessCreator.init)
    }

    private func gpuTime(_ client: io_registry_entry_t) -> UInt64? {
        guard let usage = IORegistryEntryCreateCFProperty(client, "AppUsage" as CFString, nil, 0)?
            .takeRetainedValue() as? [[String: Any]] else { return nil }
        let counters = usage.compactMap { ($0["accumulatedGPUTime"] as? NSNumber)?.uint64Value }
        guard !counters.isEmpty else { return nil }
        return counters.reduce(0, &+)
    }
}
