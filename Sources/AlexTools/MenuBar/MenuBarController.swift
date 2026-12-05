import AppKit
import ApplicationServices
import SwiftUI

enum MenuBarIconScope {
    case all, hidden

    var title: String { self == .hidden ? "Скрытые значки" : "Значки строки меню" }
}

enum MenuBarSettingsTab: String, CaseIterable, Identifiable {
    case icons = "Значки", metrics = "Мониторинг"
    var id: Self { self }
}

@MainActor
final class MenuBarController: NSObject, ObservableObject {
    @Published private(set) var values = SystemMetrics()
    @Published private(set) var icons: [StatusIcon] = []
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var discovering = false
    @Published private(set) var managed = false
    @Published private(set) var message: String?
    @Published private(set) var rules: [String: String]
    @Published private(set) var enabledMetrics: Set<String>
    @Published private var processorReadings: [String: String]
    @Published private var metricThresholds: [MenuMetric: [MetricSignal: MetricThresholds]]
    @Published private(set) var hiddenOwners: Set<String> = []
    @Published private(set) var iconPanelScope: MenuBarIconScope?
    @Published private(set) var panelHiddenOwners: Set<String> = []
    @Published private(set) var panelHiddenMetrics: Set<MenuMetric> = []
    @Published var isInspecting = false
    @Published var settingsTab = MenuBarSettingsTab.icons
    var openIconPanel: (() -> Void)?
    var dividerIsVisible: (() -> Bool)?

    private let defaults: UserDefaults
    private let sampler = SystemMetricsSampler()
    private let scanQueue = DispatchQueue(label: "com.alextools.menubar", qos: .utility)
    private let visibility = MenuBarVisibility()
    private var metricsItem: NSStatusItem?
    private let detailsPopover = MetricDetailsPopover()
    private var displayedBadges: [MetricBadge] = []
    private var displayedDarkAppearance = false
    private var describedMetrics = ""
    private var history: [MetricHistoryPoint] = []
    private var sampling = false
    private var lastSample = ContinuousClock.now - .seconds(2)
    private var processes: [StatusProcess] = []
    private var activeUntil: [String: Date] = [:]
    private var enabledAt: Date?
    private var lastScan: Date = .distantPast
    private var inventory: [String: StatusIcon] = [:]
    private var temporaryIconOwner: String?
    private var compactPressID: UUID?
    private var iconReleaseTask: Task<Void, Never>?
    private var iconClickMonitor: Any?
    private var localIconClickMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var retryVisibilityAt = Date.distantPast
    private let ownBundle = Bundle.main.bundleIdentifier ?? "com.alextools.menu"
    private static let runningFromApplications = Bundle.main.bundleURL.standardizedFileURL.path.hasPrefix("/Applications/")

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        MenuMetricPreferences.migrate(in: defaults)
        rules = defaults.dictionary(forKey: MenuMetricPreferences.visibilityKey) as? [String: String] ?? [:]
        enabledMetrics = Set(defaults.stringArray(forKey: MenuMetricPreferences.enabledKey) ?? [])
        processorReadings = defaults.dictionary(forKey: MenuMetricPreferences.readingsKey) as? [String: String] ?? [:]
        if let data = defaults.data(forKey: MenuMetricPreferences.thresholdsKey),
           let thresholds = try? PropertyListDecoder().decode([MenuMetric: [MetricSignal: MetricThresholds]].self, from: data) {
            metricThresholds = thresholds
        } else {
            metricThresholds = [:]
        }
        super.init()
    }

    var canManage: Bool { visibility.available }
    var needsApplicationsFolder: Bool { canManage && !Self.runningFromApplications }

    func start() {
        detailsPopover.didOpen = { [weak self] in self?.sample(force: true) }
        managed = defaults.bool(forKey: "menuBar.manageApps") && canManage
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] event in
                let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let restartsMenuBar = app?.bundleIdentifier == "com.apple.MenuBarAgent"
                Task { @MainActor in
                    if restartsMenuBar { self?.resumeVisibility() }
                    else { self?.refreshIcons(force: true) }
                }
            })
        }
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.applyVisibility() }
        })
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.resumeVisibility() }
            })
        }
        tick()
    }

    func stop() {
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
        endCompactPress(reapply: false)
        restoreVisibility()
        detailsPopover.stop()
    }

    func tick() {
        refreshIcons()
        if retryVisibilityAt != .distantPast, Date() >= retryVisibilityAt { applyVisibility() }
        sample()
    }

    func mode(for id: String) -> StatusVisibility {
        rules[id].flatMap(StatusVisibility.init(rawValue:)) ?? .always
    }

    func mode(for metric: MenuMetric) -> StatusVisibility { mode(for: "metric.\(metric.rawValue)") }

    func readings(for metric: MenuMetric) -> ProcessorReadings {
        processorReadings[metric.id].flatMap(ProcessorReadings.init(rawValue:)) ?? .both
    }

    func setReadings(_ format: ProcessorReadings, for metric: MenuMetric) {
        processorReadings[metric.id] = format.rawValue
        defaults.set(processorReadings, forKey: MenuMetricPreferences.readingsKey)
        updateStatusItems()
    }

    func thresholds(for metric: MenuMetric, signal: MetricSignal) -> MetricThresholds {
        metricThresholds[metric]?[signal] ?? signal.defaultThresholds
    }

    func setThreshold(_ value: Int, at level: MetricSeverity, for metric: MenuMetric, signal: MetricSignal) {
        var thresholds = thresholds(for: metric, signal: signal)
        thresholds.set(value, at: level, for: signal)
        metricThresholds[metric, default: [:]][signal] = thresholds
        if let data = try? PropertyListEncoder().encode(metricThresholds) {
            defaults.set(data, forKey: MenuMetricPreferences.thresholdsKey)
        }
        updateStatusItems()
    }

    func severity(for metric: MenuMetric) -> MetricSeverity? {
        switch mode(for: metric) {
        case .always: .normal
        case .hidden: nil
        case .active:
            metric.severity(values, showing: readings(for: metric), thresholds: metricThresholds[metric] ?? [:])
        }
    }

    func setMode(_ mode: StatusVisibility, for id: String) {
        rules[id] = mode.rawValue
        defaults.set(rules, forKey: MenuMetricPreferences.visibilityKey)
        retryVisibilityAt = .distantPast
        applyVisibility()
    }

    func setMode(_ mode: StatusVisibility, for metric: MenuMetric) {
        setMode(mode, for: "metric.\(metric.rawValue)")
        updateStatusItems()
    }

    func setMetric(_ metric: MenuMetric, enabled: Bool) {
        if enabled {
            if metric.isProcessor && processorReadings[metric.id] == nil { setReadings(.both, for: metric) }
            enabledMetrics.insert(metric.id)
        } else {
            enabledMetrics.remove(metric.id)
        }
        defaults.set(enabledMetrics.sorted(), forKey: MenuMetricPreferences.enabledKey)
        if enabled { sample() }
        updateStatusItems()
    }

    func showMetricDetails(_ metric: MenuMetric, below anchor: NSRect, on screen: NSScreen) {
        detailsPopover.present(metric, below: anchor, on: screen)
    }

    func setManaged(_ enabled: Bool) {
        managed = enabled && canManage
        defaults.set(managed, forKey: "menuBar.manageApps")
        retryVisibilityAt = .distantPast
        message = nil
        if managed {
            enabledAt = Date()
            refreshIcons(force: true)
        } else {
            restoreVisibility()
        }
    }

    func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.MenuBar-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func setIconPanel(_ scope: MenuBarIconScope?) {
        guard scope != iconPanelScope else { return }
        iconPanelScope = scope
        if let scope {
            panelHiddenOwners = hiddenOwners.union(hiddenBundles(at: Date()))
            if scope == .all { restoreVisibility() }
        } else {
            applyVisibility()
            panelHiddenOwners = []
        }
        updateStatusItems()
        refreshIcons(force: true)
    }

    func pressIcon(_ icon: StatusIcon, completion: @escaping (Bool) -> Void) {
        let running = MenuBarInventory.processes()
        scanQueue.async {
            let opened = MenuBarInventory.press(icon, in: running)
            DispatchQueue.main.async { completion(opened) }
        }
    }

    func pressCompactIcon(_ icon: StatusIcon, closePanel: () -> Void) {
        endCompactPress(reapply: false)
        let pressID = UUID()
        compactPressID = pressID
        if managed, let owner = icon.bundleID, hiddenBundles(at: Date()).contains(owner) {
            temporaryIconOwner = owner
        }
        closePanel()
        let delay: Duration = temporaryIconOwner == nil ? .milliseconds(80) : .milliseconds(300)
        Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, self.compactPressID == pressID else { return }
            self.pressIcon(icon) { [weak self] opened in
                guard let self, self.compactPressID == pressID else { return }
                if !opened, let owner = icon.bundleID {
                    NSRunningApplication.runningApplications(withBundleIdentifier: owner).first?.activate()
                }
                if self.temporaryIconOwner != nil {
                    self.watchForEndOfCompactPress(pressID)
                } else {
                    self.endCompactPress()
                }
            }
        }
    }

    private func watchForEndOfCompactPress(_ pressID: UUID) {
        iconReleaseTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            guard let self, self.compactPressID == pressID else { return }
            self.endCompactPress()
        }
        let afterClick: () -> Void = { [weak self] in
            // Let the status menu finish handling the click before restoring visibility.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let self, self.compactPressID == pressID else { return }
                self.endCompactPress()
            }
        }
        iconClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { _ in
            afterClick()
        }
        localIconClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .rightMouseUp]) { event in
            afterClick()
            return event
        }
    }

    private func endCompactPress(reapply: Bool = true) {
        iconReleaseTask?.cancel()
        iconReleaseTask = nil
        if let iconClickMonitor { NSEvent.removeMonitor(iconClickMonitor) }
        if let localIconClickMonitor { NSEvent.removeMonitor(localIconClickMonitor) }
        iconClickMonitor = nil
        localIconClickMonitor = nil
        compactPressID = nil
        if temporaryIconOwner != nil {
            temporaryIconOwner = nil
            if reapply { applyVisibility() }
        }
    }

    func refreshIcons(force: Bool = false) {
        let inspectCatalog = (isInspecting && settingsTab == .icons) || iconPanelScope == .all
        guard inspectCatalog || managed || iconPanelScope != nil else { return }
        let tracksActivity = rules.contains { !$0.key.hasPrefix("metric.") && $0.value == StatusVisibility.active.rawValue }
        let interval: TimeInterval = inspectCatalog || iconPanelScope != nil ? 4 : tracksActivity ? 6 : 20
        guard !discovering, force || Date().timeIntervalSince(lastScan) >= interval else { return }
        let trusted = AXIsProcessTrusted()
        if accessibilityGranted != trusted { accessibilityGranted = trusted }
        guard trusted else { restoreVisibility(); return }
        lastScan = Date()
        discovering = true
        let running = MenuBarInventory.processes()
        scanQueue.async { [weak self] in
            let icons = MenuBarInventory.scan(inspectCatalog ? running : running.filter { !$0.isMenuBarAgent })
            DispatchQueue.main.async { [weak self] in
                self?.receive(icons, processes: running, scannedSystemIcons: inspectCatalog)
            }
        }
    }

    private func receive(_ scanned: [StatusIcon], processes: [StatusProcess], scannedSystemIcons: Bool) {
        self.processes = processes
        discovering = false
        let running = Set(processes.compactMap(\.bundleID))
        let now = Date()
        let temporarilyHidden = hiddenOwners.union(panelHiddenOwners)
        let current = Set(scanned.map(\.id))
        for icon in scanned where icon.bundleID != ownBundle {
            if let previous = inventory[icon.id], previous.signature != icon.signature {
                activeUntil[icon.id] = now.addingTimeInterval(20)
            }
            inventory[icon.id] = icon
        }
        inventory = inventory.filter { id, icon in
            (!scannedSystemIcons && icon.isSystem) || current.contains(id) ||
                icon.bundleID.map { running.contains($0) && (temporarilyHidden.contains($0) ||
                    (!icon.isSystem && mode(for: id) != .always)) } == true
        }
        let sorted = inventory.values.sorted { lhs, rhs in
            if lhs.name != rhs.name { return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending }
            let left = lhs.x ?? .infinity
            let right = rhs.x ?? .infinity
            if left != right { return left < right }
            return lhs.id < rhs.id
        }
        if icons != sorted { icons = sorted }
        activeUntil = activeUntil.filter { $0.value > now }
        if iconPanelScope != nil {
            let resolved = panelHiddenOwners.union(hiddenBundles(at: now)).intersection(running)
            if panelHiddenOwners != resolved { panelHiddenOwners = resolved }
        }
        applyVisibility()
    }

    func canHide(_ icon: StatusIcon) -> Bool { !icon.isSystem && icon.bundleID != nil && icon.bundleID != ownBundle }

    private func hiddenBundles(at date: Date) -> Set<String> {
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let groups = Dictionary(grouping: inventory.values.filter(canHide), by: { $0.bundleID ?? "" })
        return Set(groups.compactMap { bundle, icons in
            let hide = icons.allSatisfy { icon in
                switch mode(for: icon.id) {
                case .always: return false
                case .hidden: return true
                case .active: return bundle != frontmost && (activeUntil[icon.id] ?? .distantPast) <= date
                }
            }
            return hide ? bundle : nil
        })
    }

    private func applyVisibility() {
        guard managed, accessibilityGranted, iconPanelScope != .all, Date() >= retryVisibilityAt else { return }
        retryVisibilityAt = .distantPast
        guard !needsApplicationsFolder else {
            restoreVisibility()
            message = "Запустите AlexTools из папки «Программы», чтобы macOS сохраняла оба его значка при скрытии."
            return
        }
        if let enabledAt, lastScan < enabledAt { return }
        guard dividerIsVisible?() != false else {
            restoreVisibility()
            message = "Правила применятся, когда разделитель снова появится."
            retryVisibilityAt = Date().addingTimeInterval(4)
            return
        }
        var hidden = hiddenBundles(at: Date())
        if let temporaryIconOwner { hidden.remove(temporaryIconOwner) }
        guard !hidden.isEmpty else { restoreVisibility(); message = nil; return }
        guard !inventory.values.contains(where: { !$0.isSystem && $0.bundleID == nil && $0.x != nil }) else {
            restoreVisibility()
            message = "В строке меню есть приложение без идентификатора. macOS не может сохранить его значок при скрытии других."
            return
        }
        // The system restriction is temporary. Keep all other running apps allowed.
        var allowed = Set(processes.compactMap(\.bundleID)).subtracting(hidden)
        allowed.formUnion([ownBundle, "com.apple.controlcenter", "com.apple.MenuBarAgent", "com.apple.systemuiserver"])
        visibility.apply(allowing: allowed) { [weak self] error in
            guard let self else { return }
            if let error {
                self.retryVisibilityAt = Date().addingTimeInterval(5)
                self.message = "Не удалось применить правила. Повтор через несколько секунд. \(error)"
            } else {
                self.message = nil
                self.hiddenOwners = hidden
            }
        }
    }

    private func resumeVisibility() {
        guard managed else { return }
        retryVisibilityAt = .distantPast
        visibility.restore()
        refreshIcons(force: true)
        applyVisibility()
    }

    private func restoreVisibility() {
        visibility.restore()
        if !hiddenOwners.isEmpty { hiddenOwners = [] }
    }

    private func sample(force: Bool = false) {
        let requested = requestedSamples()
        guard !requested.isEmpty, !sampling, force || ContinuousClock.now - lastSample >= .seconds(1) else { return }
        lastSample = .now
        sampling = true
        Task { [weak self, sampler] in
            let values = await sampler.sample(requested)
            guard let self else { return }
            self.sampling = false
            if self.values != values { self.values = values }
            let now = ProcessInfo.processInfo.systemUptime
            self.history.removeAll { $0.time < now - 120 }
            self.history.append(MetricHistoryPoint(time: now, values: values))
            self.updateStatusItems()
        }
    }

    private func requestedSamples() -> SystemMetricSample {
        if isInspecting && settingsTab == .metrics { return .all }
        var requested: SystemMetricSample = []
        let detail = detailsPopover.selectedMetric
        if enabledMetrics.contains(MenuMetric.cpu.id) || detail == .cpu {
            requested.insert(.cpu)
            if readings(for: .cpu) != .usage || detail == .cpu { requested.insert(.cpuTemperature) }
        }
        if enabledMetrics.contains(MenuMetric.gpu.id) || detail == .gpu {
            requested.insert(.gpu)
            if readings(for: .gpu) != .usage || detail == .gpu { requested.insert(.gpuTemperature) }
        }
        if enabledMetrics.contains(MenuMetric.memory.id) || enabledMetrics.contains(MenuMetric.memoryPressure.id) ||
            detail == .memory || detail == .memoryPressure {
            requested.insert(.memory)
        }
        return requested
    }

    private func updateStatusItems() {
        let enabled = MenuMetric.allCases.filter { enabledMetrics.contains($0.id) }
        let levels = Dictionary(uniqueKeysWithValues: enabled.compactMap { metric in
            severity(for: metric).map { (metric, $0) }
        })
        let hidden = Set(enabled.filter { levels[$0] == nil })
        let panelMetrics = iconPanelScope == nil ? [] : hidden
        if panelHiddenMetrics != panelMetrics { panelHiddenMetrics = panelMetrics }
        let visible = iconPanelScope == .all ? enabled : enabled.filter { !hidden.contains($0) }
        guard !visible.isEmpty else {
            metricsItem?.isVisible = false
            detailsPopover.update(button: nil, badges: [], values: values, history: history)
            return
        }

        let item = metricsItem ?? makeMetricsItem()
        let badges = visible.map { metric in
            let format = readings(for: metric)
            return MetricBadge(metric: metric, format: format, reading: metric.badgeReading(values, showing: format),
                               severity: levels[metric] ?? .normal)
        }
        let isDark = item.button?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if displayedBadges != badges || displayedDarkAppearance != isDark {
            let image = MetricBadge.image(for: badges, darkAppearance: isDark)
            item.length = image.size.width + 1
            item.button?.image = image
            displayedBadges = badges
            displayedDarkAppearance = isDark
        }
        let details = visible.map { metric in
            let reading = metric.reading(values, showing: readings(for: metric)) ?? "Нет данных"
            switch levels[metric] {
            case .warning: return "\(metric.title) · \(reading) · Предупреждение"
            case .critical: return "\(metric.title) · \(reading) · Критический уровень"
            default: return "\(metric.title) · \(reading)"
            }
        }
        let description = details.joined(separator: "; ")
        if describedMetrics != description {
            item.button?.setAccessibilityValue(description)
            describedMetrics = description
        }
        if !item.isVisible { item.isVisible = true }
        detailsPopover.update(button: item.button, badges: badges, values: values, history: history)
    }

    private func makeMetricsItem() -> NSStatusItem {
        let item = NSStatusBar.system.statusItem(withLength: 0)
        // Reuse the saved menu-bar position of the old CPU item.
        item.autosaveName = "AlexTools.Metric.cpu"
        item.button?.imagePosition = .imageOnly
        item.button?.setAccessibilityLabel("Мониторинг AlexTools")
        item.button?.target = self
        item.button?.action = #selector(showMetricDetails(_:))
        metricsItem = item
        return item
    }

    @objc private func showMetricDetails(_ button: NSStatusBarButton) { detailsPopover.activate(button) }
}
