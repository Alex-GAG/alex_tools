import AppKit
import SwiftUI

struct MenuBarIconImage: View {
    let icon: StatusIcon
    var size: CGFloat = 32

    var body: some View {
        Group {
            if let bundle = icon.bundleID, !icon.isSystem,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "menubar.rectangle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.violet)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.violet.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct HiddenMenuBarIconStrip: View {
    @ObservedObject var controller: MenuBarController
    let close: () -> Void
    let openSettings: () -> Void
    let openMetric: (MenuMetric) -> Void
    let requestQuit: () -> Void
    let resize: (CGSize) -> Void

    private static let cell: CGFloat = 26
    private static let appIconSize: CGFloat = 18 * 1.2
    private static let symbolSize: CGFloat = 15 * 1.2
    private static let padding: CGFloat = 7
    private static let spacing: CGFloat = 4
    private static let maxColumns = 8
    private static let maxRows = 3

    private var icons: [StatusIcon] {
        controller.icons.filter { $0.bundleID.map(controller.panelHiddenOwners.contains) == true }
    }

    private var metrics: [MenuMetric] {
        MenuMetric.allCases.filter { controller.panelHiddenMetrics.contains($0) }
    }

    private var count: Int { icons.count + metrics.count }
    private var columns: Int { min(max(count, 1), Self.maxColumns) }
    private var rows: Int { max(1, (count + columns - 1) / columns) }

    static func size(itemCount: Int) -> CGSize {
        let columns = min(max(itemCount, 1), maxColumns)
        let rows = min(maxRows, max(1, (itemCount + columns - 1) / columns))
        let gridWidth = itemCount == 0 ? 128 : CGFloat(columns) * cell + CGFloat(columns - 1) * spacing
        let width = 2 * padding + gridWidth + 1 + 3 * spacing + 2 * cell
        let height = 2 * padding + CGFloat(rows) * cell + CGFloat(rows - 1) * spacing
        return CGSize(width: width, height: height)
    }

    var body: some View {
        let size = Self.size(itemCount: count)
        HStack(alignment: .top, spacing: Self.spacing) {
            if count == 0 {
                Group {
                    if controller.discovering {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(controller.accessibilityGranted ? "Нет скрытых значков" : "Нужен доступ")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 128, height: Self.cell)
            } else if rows > Self.maxRows {
                ScrollView { grid.padding(.trailing, 1) }
                    .scrollIndicators(.hidden)
                    .frame(height: size.height - 2 * Self.padding)
            } else {
                grid
            }
            Rectangle().fill(Palette.line).frame(width: 1, height: Self.cell)
            Button(action: openSettings) {
                Image(systemName: "gearshape")
                    .font(.system(size: Self.symbolSize, weight: .medium))
                    .frame(width: Self.cell, height: Self.cell)
            }
            .buttonStyle(.borderless)
            .help("Настроить значки")
            .accessibilityLabel("Настроить значки")
            Button(action: requestQuit) {
                Image(systemName: "power")
                    .font(.system(size: Self.symbolSize, weight: .medium))
                    .frame(width: Self.cell, height: Self.cell)
            }
            .buttonStyle(.borderless)
            .help("Выйти из AlexTools")
            .accessibilityLabel("Выйти из AlexTools")
        }
        .padding(Self.padding)
        .frame(width: size.width, height: size.height)
        .background(Palette.canvas, in: RoundedRectangle(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11).strokeBorder(Palette.line)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Скрытые значки")
        .onChange(of: size) { resize($0) }
        .onExitCommand(perform: close)
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.cell), spacing: Self.spacing), count: columns),
                  spacing: Self.spacing) {
            ForEach(icons) { icon in
                let label = icon.label.isEmpty ? icon.name : "\(icon.name) · \(icon.label)"
                Button {
                    controller.pressCompactIcon(icon, closePanel: close)
                } label: {
                    MenuBarIconImage(icon: icon, size: Self.appIconSize)
                        .frame(width: Self.cell, height: Self.cell)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(label)
                .accessibilityLabel(label)
            }
            ForEach(metrics) { metric in
                Button { openMetric(metric) } label: {
                    Image(systemName: metric.icon)
                        .font(.system(size: Self.symbolSize, weight: .medium))
                        .frame(width: Self.cell, height: Self.cell)
                }
                .buttonStyle(.borderless)
                .help(metric.reading(controller.values, showing: controller.readings(for: metric))
                    .map { "\(metric.title) · \($0)" } ?? metric.title)
                .accessibilityLabel(metric.title)
            }
        }
    }
}

struct MenuBarIconPanel: View {
    @ObservedObject var controller: MenuBarController
    let close: () -> Void
    let openSettings: () -> Void
    @ViewState private var search = ""
    @ViewState private var feedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "menubar.arrow.up.rectangle").foregroundStyle(Palette.violet)
                Text(MenuBarIconScope.all.title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: close) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("Закрыть панель значков")
            }
            Text("Скрытые значки видны в строке меню, пока открыта панель.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Поиск значка", text: $search)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if filteredIcons.isEmpty {
                        if controller.discovering {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(emptyMessage)
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 158), spacing: 8)], spacing: 8) {
                            ForEach(filteredIcons) { icon in iconButton(icon) }
                        }
                    }
                    ForEach(enabledMetrics) { metric in
                        Label {
                            HStack {
                                Text(metric.title)
                                Spacer()
                                Text(metric.reading(controller.values, showing: controller.readings(for: metric)) ?? "—")
                                    .monospacedDigit()
                            }
                        } icon: {
                            Image(systemName: metric.icon).foregroundStyle(Palette.violet)
                        }
                        .font(.caption)
                    }
                }
                .padding(.trailing, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            if let feedback {
                Text(feedback).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Настроить значки…", action: openSettings)
                Spacer()
                Button("Закрыть", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 420, height: 406)
        .background(Palette.canvas)
        .onExitCommand(perform: close)
    }

    private var filteredIcons: [StatusIcon] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let icons = controller.icons
        guard !query.isEmpty else { return icons }
        return icons.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.label.localizedCaseInsensitiveContains(query) }
    }

    private var enabledMetrics: [MenuMetric] {
        MenuMetric.allCases.filter { controller.enabledMetrics.contains($0.id) }
    }

    private var emptyMessage: String {
        if !controller.accessibilityGranted { return "Для списка значков нужен универсальный доступ." }
        return "Значки не найдены"
    }

    private func iconButton(_ icon: StatusIcon) -> some View {
        Button {
            feedback = nil
            controller.pressIcon(icon) { opened in
                if !opened { feedback = "Нажмите «\(icon.label.isEmpty ? icon.name : icon.label)» в строке меню." }
            }
        } label: {
            HStack(spacing: 8) {
                MenuBarIconImage(icon: icon)
                VStack(alignment: .leading, spacing: 3) {
                    Text(icon.name).font(.callout.weight(.semibold)).lineLimit(1)
                    if !icon.label.isEmpty { Text(icon.label).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .modifier(Surface(radius: 10))
        }
        .buttonStyle(.plain)
        .help("Открыть значок в строке меню")
    }
}
