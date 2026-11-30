import AppKit
import SwiftUI

struct MenuBarSettingsView: View {
    @ObservedObject var controller: MenuBarController
    @ObservedObject var mouse: MouseController
    @ViewState private var query = ""
    @AppStorage("showInMenuBar") private var showsAlexToolsIcon = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("Раздел", selection: $controller.settingsTab) {
                ForEach(MenuBarSettingsTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 27)
            .padding(.vertical, 13)
            ScrollView {
                Group {
                    switch controller.settingsTab {
                    case .icons: iconCatalog
                    case .metrics: metricCatalog
                    }
                }
                .padding(.horizontal, 27)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear {
            controller.isInspecting = true
            controller.refreshIcons(force: true)
            controller.tick()
        }
        .onChange(of: controller.settingsTab) { _ in
            controller.refreshIcons(force: true)
            controller.tick()
        }
        .onDisappear { controller.isInspecting = false }
    }

    private var iconCatalog: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 11) {
                symbol("menubar.rectangle", tint: Palette.violet)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Значки приложений").font(.headline)
                    Text("\(controller.icons.count) найдено")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Показать все значки…") { controller.openIconPanel?() }
                Button { controller.refreshIcons(force: true) } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(controller.discovering || !controller.accessibilityGranted)
                .help("Обновить список значков")
                .accessibilityLabel("Обновить список значков")
                Button("Настройки macOS…") { controller.openSystemSettings() }
            }
            .padding(14)
            .modifier(Surface())

            if !controller.accessibilityGranted {
                MousePermissionRow(controller: mouse).padding(14).modifier(Surface())
            } else {
                if controller.canManage {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Применять правила к строке меню", isOn: Binding(
                            get: { controller.managed }, set: { controller.setManaged($0) }
                        )).toggleStyle(.switch)
                        Text("При активности значок появляется при изменении статуса или когда приложение на переднем плане. macOS 27 скрывает несколько значков одного приложения вместе.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if controller.needsApplicationsFolder {
                            Label("Для скрытия запускайте AlexTools из папки «Программы».", systemImage: "folder")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if let message = controller.message {
                            Label(message, systemImage: "exclamationmark.circle")
                                .font(.caption).foregroundStyle(.red)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(Surface())
                }
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Поиск приложения или значка", text: $query).textFieldStyle(.plain)
                }
                .padding(10)
                .modifier(Surface(radius: 10))

                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack {
                        symbol("pin.fill", tint: Palette.violet)
                        Text(showsAlexToolsIcon ? "AlexTools и разделитель" : "Разделитель скрытых значков")
                            .font(.callout.weight(.semibold))
                        Spacer()
                        Text("Закреплены").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .modifier(Surface(radius: 11))
                }

                if matchingIcons.isEmpty {
                    if controller.discovering {
                        ProgressView().controlSize(.small).padding(12)
                    } else {
                        Text(query.isEmpty ? "Значки пока не найдены" : "Ничего не найдено")
                            .font(.callout).foregroundStyle(.secondary).padding(12)
                    }
                } else {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(matchingIcons) { icon in iconRow(icon) }
                    }
                }
            }
        }
    }

    private var matchingIcons: [StatusIcon] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return controller.icons }
        return controller.icons.filter {
            $0.name.localizedCaseInsensitiveContains(search) || $0.label.localizedCaseInsensitiveContains(search)
        }
    }

    private func iconRow(_ icon: StatusIcon) -> some View {
        HStack(spacing: 10) {
            MenuBarIconImage(icon: icon)
            VStack(alignment: .leading, spacing: 4) {
                Text(icon.name).font(.callout.weight(.semibold))
                if !icon.label.isEmpty {
                    Text(icon.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let bundle = icon.bundleID, controller.hiddenOwners.contains(bundle) {
                    Text("Сейчас скрыт").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if controller.canManage && controller.canHide(icon) {
                policyPicker("Видимость: \(icon.name) \(icon.label)", selection: Binding(
                    get: { controller.mode(for: icon.id) }, set: { controller.setMode($0, for: icon.id) }
                ))
            } else {
                Label(icon.isSystem ? "macOS" : "Системные настройки", systemImage: "lock")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .modifier(Surface(radius: 11))
    }

    private var metricCatalog: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 235), spacing: 12, alignment: .topLeading)], spacing: 12) {
            ForEach(MenuMetric.allCases) { metric in metricCard(metric) }
        }
    }

    private func metricCard(_ metric: MenuMetric) -> some View {
        let enabled = controller.enabledMetrics.contains(metric.id)
        let format = controller.readings(for: metric)
        let mode = controller.mode(for: metric)
        let reading = metric.reading(controller.values, showing: format)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                symbol(metric.icon, tint: severityColor(controller.severity(for: metric)))
                Spacer()
                Toggle("Показать в строке меню: \(metric.title)", isOn: Binding(
                    get: { enabled }, set: { controller.setMetric(metric, enabled: $0) }
                )).toggleStyle(.switch).labelsHidden()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(metric.title).font(.callout.weight(.semibold))
                Text(reading ?? "Нет данных")
                    .font(.system(size: 21, weight: .semibold, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
                    .foregroundStyle(reading == nil ? Color.secondary : Color.primary)
            }
            if metric.isProcessor {
                readingsPicker(for: metric)
            }
            policyPicker("Видимость: \(metric.title)", selection: Binding(
                get: { controller.mode(for: metric) }, set: { controller.setMode($0, for: metric) }
            ), forMetrics: true)
            .disabled(!enabled)
            if mode == .active {
                metricConditions(metric, format: format).disabled(!enabled)
            }
        }
        .padding(14)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .modifier(Surface())
    }

    private func readingsPicker(for metric: MenuMetric) -> some View {
        let picker = Picker("Показания \(metric.shortTitle)", selection: Binding(
            get: { controller.readings(for: metric) }, set: { controller.setReadings($0, for: metric) }
        )) {
            ForEach(ProcessorReadings.allCases) { option in Text(option.title).tag(option) }
        }
        return ViewThatFits(in: .horizontal) {
            picker.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
            picker.pickerStyle(.menu)
        }
        .controlSize(.small)
        .labelsHidden()
    }

    private func metricConditions(_ metric: MenuMetric, format: ProcessorReadings) -> some View {
        let signals = metric.signals(showing: format)
        return VStack(alignment: .leading, spacing: 7) {
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 7, verticalSpacing: 5) {
                GridRow {
                    Text("От")
                    ForEach(signals) { signal in
                        Text(signal.title).lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                ForEach(MetricSeverity.allCases, id: \.self) { level in
                    GridRow {
                        HStack(spacing: 4) {
                            Circle().fill(severityColor(level)).frame(width: 5, height: 5)
                                .accessibilityHidden(true)
                            Text(level.title).font(.caption)
                        }
                        ForEach(signals) { signal in
                            thresholdControl(metric, signal: signal, level: level)
                        }
                    }
                }
            }
            if signals.count == 2 {
                Text("Достаточно одного условия.").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func thresholdControl(_ metric: MenuMetric, signal: MetricSignal, level: MetricSeverity) -> some View {
        let label = "\(metric.shortTitle), \(signal.title), \(level.title)"
        let threshold = Binding(
            get: { controller.thresholds(for: metric, signal: signal)[level] },
            set: { controller.setThreshold($0, at: level, for: metric, signal: signal) }
        )
        return Group {
            if signal == .memoryPressure {
                Picker(label, selection: threshold) {
                    ForEach(SystemMetrics.MemoryPressure.allCases, id: \.self) { pressure in
                        Text(pressure.title).tag(Int(pressure.rawValue))
                    }
                }
                .labelsHidden()
                .frame(width: 64)
            } else {
                TextField(label, value: threshold, format: .number.grouping(.never))
                    .labelsHidden()
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 55)
            }
        }
        .controlSize(.small)
    }

    private func severityColor(_ severity: MetricSeverity?) -> Color {
        switch severity {
        case .warning: .yellow
        case .critical: .red
        default: Palette.violet
        }
    }

    private func symbol(_ name: String, tint: Color) -> some View {
        Image(systemName: name).font(.system(size: 15, weight: .semibold)).foregroundStyle(tint)
            .frame(width: 32, height: 32)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }

    private func policyPicker(_ label: String, selection: Binding<StatusVisibility>, forMetrics: Bool = false) -> some View {
        Picker(label, selection: selection) {
            ForEach(StatusVisibility.allCases) { policy in
                Text(forMetrics && policy == .active ? "Условия" : policy.title).tag(policy)
            }
        }
        .labelsHidden()
        .frame(width: 146)
    }
}
