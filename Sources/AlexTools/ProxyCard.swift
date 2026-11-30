import AppKit
import Charts
import RelayCore
import SwiftUI

struct ProxyCard: View {
    let profile: ProxyProfile
    @ObservedObject var store: ProxyStore
    let edit: () -> Void
    @ViewState private var period = 7
    @ViewState private var confirmDelete = false

    private var status: ProxyRunState { store.status[profile.id] ?? .off }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            connectionRow
            if case .failed(let message) = status {
                HStack {
                    Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                    Spacer()
                    Button("Повторить") { store.retry(profile) }
                }
            }
            if let probe = store.probes[profile.id] { probeResult(probe) }
            Divider()
            statistics
        }
        .padding(16)
        .modifier(Surface())
        .confirmationDialog("Удалить прокси \(profile.localAddress) и его статистику?", isPresented: $confirmDelete) {
            Button("Удалить прокси", role: .destructive) { store.delete(profile) }
            Button("Отмена", role: .cancel) {}
        }
    }

    private var connectionRow: some View {
        HStack(spacing: 11) {
            Circle().fill(statusColor).frame(width: 8, height: 8).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 9) {
                    Text(profile.localAddress)
                        .font(.system(size: 16, weight: .semibold, design: .monospaced))
                        .accessibilityLabel("Адрес для приложений \(profile.localAddress)")
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(profile.localAddress, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Скопировать локальный адрес")
                    .help("Скопировать \(profile.localAddress) для настройки SOCKS5 в другом приложении")
                    Text(status.label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text(profile.address.display)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(profile.address.display)
                    .accessibilityLabel("Внешний прокси \(profile.address.display)")
            }
            .layoutPriority(1)
            Spacer(minLength: 1)
            Toggle("Прокси \(profile.localAddress)", isOn: Binding(
                get: { profile.enabled },
                set: { store.setEnabled(profile, $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            Button("Проверить") { store.check(profile) }
                .disabled(checkInProgress)
                .help("Проверить авторизацию и HTTP-подключение к example.com через внешний прокси")
            Menu {
                Button(action: edit) { Label("Изменить", systemImage: "pencil") }
                Button(role: .destructive) { confirmDelete = true } label: {
                    Label("Удалить", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 16))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Действия с прокси \(profile.localAddress)")
        }
    }

    private var statusColor: Color {
        switch status {
        case .off: return .secondary
        case .starting: return .orange
        case .listening: return Palette.teal
        case .failed: return .red
        }
    }

    private var checkInProgress: Bool {
        if case .running? = store.probes[profile.id] { return true }
        return false
    }

    @ViewBuilder
    private func probeResult(_ probe: ProbeState) -> some View {
        switch probe {
        case .running:
            HStack(spacing: 7) {
                ProgressView().controlSize(.mini)
                Text("Проверка внешнего прокси…").foregroundStyle(.secondary)
            }
        case .success(let duration):
            Label("Внешний прокси отвечает · \(duration) мс", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Palette.teal)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.circle")
                .foregroundStyle(.red)
        }
    }

    private var statistics: some View {
        let days = store.days(for: profile.id, count: period)
        let total = days.reduce(into: TrafficCount()) { $0.add($1.count) }
        let incoming = "Входящий"
        let outgoing = "Исходящий"

        return VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Трафик").font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Picker("Период статистики", selection: $period) {
                    Text("7 дней").tag(7)
                    Text("30 дней").tag(30)
                    Text("90 дней").tag(90)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 242)
            }

            HStack(spacing: 18) {
                metric(incoming, bytes: total.incoming, icon: "arrow.down", color: Palette.violet)
                Divider().frame(height: 41)
                metric(outgoing, bytes: total.outgoing, icon: "arrow.up", color: Palette.teal)
            }

            if total.incoming > 0 || total.outgoing > 0 {
                Chart(days) { day in
                    BarMark(x: .value("День", day.date, unit: .day),
                            y: .value("Байты", Double(day.count.incoming)))
                        .position(by: .value("Направление", incoming))
                        .foregroundStyle(Palette.violet)
                        .accessibilityLabel(incoming)
                        .accessibilityValue(TrafficFormat.bytes(day.count.incoming))
                    BarMark(x: .value("День", day.date, unit: .day),
                            y: .value("Байты", Double(day.count.outgoing)))
                        .position(by: .value("Направление", outgoing))
                        .foregroundStyle(Palette.teal)
                        .accessibilityLabel(outgoing)
                        .accessibilityValue(TrafficFormat.bytes(day.count.outgoing))
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day, count: period == 7 ? 1 : period == 30 ? 6 : 18)) {
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.day().month(.abbreviated))
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine()
                        if let bytes = value.as(Double.self) {
                            AxisValueLabel { Text(TrafficFormat.number(bytes)) }
                        }
                    }
                }
                .frame(height: 133)
                .accessibilityLabel("Трафик по дням")
            } else {
                Text("За этот период трафика пока нет.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 63)
                    .background(Palette.canvas, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func metric(_ title: String, bytes: UInt64, icon: String, color: Color) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout).foregroundStyle(.secondary)
                Text(TrafficFormat.bytes(bytes)).font(.system(size: 21, weight: .semibold)).monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private enum TrafficFormat {
    static func bytes(_ bytes: UInt64) -> String { number(Double(bytes)) }

    static func number(_ bytes: Double) -> String {
        let units = ["Б", "КБ", "МБ", "ГБ", "ТБ", "ПБ", "ЭБ"]
        var value = bytes
        var unit = 0
        while value >= 1000, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        let amount = value.formatted(.number.precision(.fractionLength(0...(unit == 0 ? 0 : 1)))
            .locale(Locale(identifier: "ru_RU")))
        return "\(amount) \(units[unit])"
    }
}
