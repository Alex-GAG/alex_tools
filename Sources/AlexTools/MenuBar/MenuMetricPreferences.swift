import Foundation

enum StatusVisibility: String, CaseIterable, Identifiable {
    case always, hidden, active
    var id: String { rawValue }
    var title: String {
        switch self {
        case .always: "Показан всегда"
        case .hidden: "Скрыт всегда"
        case .active: "При активности"
        }
    }
}

enum MenuMetricPreferences {
    static let enabledKey = "menuBar.metrics"
    static let visibilityKey = "menuBar.visibility"
    static let readingsKey = "menuBar.processorReadings"
    static let thresholdsKey = "menuBar.metricThresholds"

    static func migrate(in defaults: UserDefaults) {
        var enabled = Set(defaults.stringArray(forKey: enabledKey) ?? [])
        var rules = defaults.dictionary(forKey: visibilityKey) as? [String: String] ?? [:]
        var readings = defaults.dictionary(forKey: readingsKey) as? [String: String] ?? [:]
        var changed = false
        for metric in [MenuMetric.cpu, .gpu] {
            let temperatureID = "\(metric.id)Temperature"
            let usageEnabled = enabled.contains(metric.id)
            let temperatureEnabled = enabled.remove(temperatureID) != nil
            guard temperatureEnabled || (usageEnabled && readings[metric.id] == nil) else { continue }

            if readings[metric.id] == nil {
                let format: ProcessorReadings
                switch (usageEnabled, temperatureEnabled) {
                case (true, true): format = .both
                case (true, false): format = .usage
                case (false, _): format = .temperature
                }
                readings[metric.id] = format.rawValue

                if temperatureEnabled {
                    let modes = [usageEnabled ? "metric.\(metric.id)" : nil, "metric.\(temperatureID)"]
                        .compactMap { $0 }
                        .map { rules[$0].flatMap(StatusVisibility.init(rawValue:)) ?? .always }
                    // Keep the combined item visible whenever either of the previous items could appear.
                    let mode = [StatusVisibility.always, .active, .hidden].first(where: modes.contains) ?? .always
                    rules["metric.\(metric.id)"] = mode.rawValue
                }
            }
            enabled.insert(metric.id)
            rules.removeValue(forKey: "metric.\(temperatureID)")
            changed = true
        }
        guard changed else { return }
        defaults.set(rules, forKey: visibilityKey)
        defaults.set(readings, forKey: readingsKey)
        defaults.set(enabled.sorted(), forKey: enabledKey)
    }
}
