enum MetricSeverity: Int, CaseIterable, Comparable {
    case normal, warning, critical

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    var title: String {
        switch self {
        case .normal: "Показ"
        case .warning: "Жёлтый"
        case .critical: "Красный"
        }
    }
}

enum MetricSignal: String, Codable, Identifiable {
    case processorUsage, temperature, memoryUsage, memoryPressure

    var id: Self { self }

    var title: String {
        switch self {
        case .processorUsage: "Загрузка, %"
        case .temperature: "Температура, °C"
        case .memoryUsage: "Занято, %"
        case .memoryPressure: "Давление"
        }
    }

    var defaultThresholds: MetricThresholds {
        switch self {
        case .processorUsage: .init(show: 50, warning: 75, critical: 90)
        case .temperature: .init(show: 75, warning: 85, critical: 95)
        case .memoryUsage: .init(show: 80, warning: 90, critical: 95)
        case .memoryPressure:
            .init(show: Int(SystemMetrics.MemoryPressure.warning.rawValue),
                  warning: Int(SystemMetrics.MemoryPressure.warning.rawValue),
                  critical: Int(SystemMetrics.MemoryPressure.critical.rawValue))
        }
    }

    func bounded(_ value: Int) -> Int {
        switch self {
        case .processorUsage, .memoryUsage: min(max(0, value), 100)
        case .temperature: min(max(0, value), 125)
        case .memoryPressure:
            if value >= SystemMetrics.MemoryPressure.critical.rawValue { Int(SystemMetrics.MemoryPressure.critical.rawValue) }
            else if value >= SystemMetrics.MemoryPressure.warning.rawValue { Int(SystemMetrics.MemoryPressure.warning.rawValue) }
            else { Int(SystemMetrics.MemoryPressure.normal.rawValue) }
        }
    }
}

struct MetricThresholds: Codable, Equatable {
    private(set) var show: Int
    private(set) var warning: Int
    private(set) var critical: Int

    subscript(level: MetricSeverity) -> Int {
        switch level {
        case .normal: show
        case .warning: warning
        case .critical: critical
        }
    }

    mutating func set(_ value: Int, at level: MetricSeverity, for signal: MetricSignal) {
        let value = signal.bounded(value)
        switch level {
        case .normal:
            show = value
            warning = max(warning, value)
            critical = max(critical, value)
        case .warning:
            show = min(show, value)
            warning = value
            critical = max(critical, value)
        case .critical:
            show = min(show, value)
            warning = min(warning, value)
            critical = value
        }
    }

    func severity(at value: Int?) -> MetricSeverity? {
        guard let value, value >= show else { return nil }
        if value >= critical { return .critical }
        if value >= warning { return .warning }
        return .normal
    }
}

extension MenuMetric {
    func signals(showing format: ProcessorReadings) -> [MetricSignal] {
        switch self {
        case .cpu, .gpu:
            switch format {
            case .usage: [.processorUsage]
            case .temperature: [.temperature]
            case .both: [.processorUsage, .temperature]
            }
        case .memory: [.memoryUsage]
        case .memoryPressure: [.memoryPressure]
        }
    }

    func severity(_ values: SystemMetrics, showing format: ProcessorReadings,
                  thresholds: [MetricSignal: MetricThresholds]) -> MetricSeverity? {
        signals(showing: format).compactMap { signal in
            (thresholds[signal] ?? signal.defaultThresholds).severity(at: value(of: signal, in: values))
        }.max()
    }

    private func value(of signal: MetricSignal, in values: SystemMetrics) -> Int? {
        switch signal {
        case .processorUsage: usage(values)
        case .temperature: temperature(values)
        case .memoryUsage: values.memoryPercent
        case .memoryPressure: values.pressure.map { Int($0.rawValue) }
        }
    }
}
