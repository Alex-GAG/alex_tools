import SwiftUI

struct MetricHistoryPoint {
    let time: TimeInterval
    let values: SystemMetrics

    func value(for metric: MenuMetric) -> Int? {
        switch metric {
        case .cpu: values.cpu
        case .gpu: values.gpu
        case .memory: values.memoryPercent
        case .memoryPressure:
            values.pressure.flatMap { SystemMetrics.MemoryPressure.allCases.firstIndex(of: $0) }
        }
    }
}

@MainActor
final class MetricDetailsState: ObservableObject {
    let metric: MenuMetric
    @Published var values: SystemMetrics
    @Published var history: [MetricHistoryPoint]
    @Published var details = MetricDetails(reading: true)

    init(metric: MenuMetric, values: SystemMetrics, history: [MetricHistoryPoint]) {
        self.metric = metric
        self.values = values
        self.history = history
    }
}

struct MetricDetailsView: View {
    @ObservedObject var state: MetricDetailsState
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(state.metric.title, systemImage: state.metric.icon)
                .font(.headline)
                .padding(14)
                .accessibilityAddTraits(.isHeader)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summary
                    graph
                    if !state.details.cores.isEmpty { cores }
                    processes
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Palette.canvas, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Palette.line).allowsHitTesting(false) }
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .onExitCommand(perform: close)
    }

    private var summary: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(state.metric.reading(state.values, showing: .both) ?? "Нет данных")
                .font(.title3.weight(.semibold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            if state.metric == .memory, let pressure = state.values.pressure {
                Text("Давление: \(pressure.title)").font(.caption).foregroundStyle(.secondary)
            }
            if state.metric == .memoryPressure, let memory = state.values.memoryPercent {
                Text("Занято \(memory)%").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var graph: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Последние 2 минуты").font(.caption.weight(.semibold))
            let maximum = state.metric == .memoryPressure ? 2 : 100
            let points = state.history.filter { $0.value(for: state.metric) != nil }
            HStack(spacing: 7) {
                VStack(alignment: .trailing) {
                    Text(maximum == 2 ? "Crit" : "100%")
                    Spacer()
                    Text(maximum == 2 ? "High" : "50%")
                    Spacer()
                    Text(maximum == 2 ? "Low" : "0%")
                }
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 31, height: 74)
                Canvas { context, size in
                    var grid = Path()
                    for y in [1, size.height / 2, size.height - 1] {
                        grid.move(to: CGPoint(x: 0, y: y))
                        grid.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    context.stroke(grid, with: .color(Palette.line), lineWidth: 1)
                    guard let latest = state.history.last?.time, points.count > 1 else { return }
                    let interpolates = maximum != 2
                    var trace = Path()
                    var previous: (time: TimeInterval, point: CGPoint)?
                    for sample in points where sample.time >= latest - 120 {
                        guard let value = sample.value(for: state.metric) else { continue }
                        let point = CGPoint(x: size.width * (1 - (latest - sample.time) / 120),
                                            y: size.height - 2 - (size.height - 4) * CGFloat(value) / CGFloat(maximum))
                        if let previous, sample.time - previous.time < 7 {
                            if !interpolates { trace.addLine(to: CGPoint(x: point.x, y: previous.point.y)) }
                            trace.addLine(to: point)
                        } else {
                            trace.move(to: point)
                        }
                        previous = (sample.time, point)
                    }
                    context.stroke(trace, with: .color(Palette.violet),
                                   style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                }
                .frame(height: 72)
                .overlay {
                    if points.count < 2 {
                        Text("Собираю историю…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("График за последние две минуты")
        }
    }

    private var cores: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Загрузка по ядрам").font(.caption.weight(.semibold))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 9), count: 4), spacing: 8) {
                ForEach(state.details.cores.indices, id: \.self) { index in
                    let usage = state.details.cores[index]
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 1) {
                            Text("\(index + 1)").foregroundStyle(.secondary)
                            Spacer(minLength: 2)
                            Text(usage.map { "\($0)%" } ?? "—")
                        }
                        .font(.system(size: 10).monospacedDigit())
                        ProgressView(value: Double(usage ?? 0), total: 100)
                            .tint(Palette.violet)
                            .controlSize(.mini)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Ядро \(index + 1)")
                    .accessibilityValue(usage.map { "\($0)%" } ?? "Нет данных")
                }
            }
        }
    }

    private var processes: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Процессы").font(.caption.weight(.semibold))
                Spacer()
                if state.metric == .gpu {
                    Text("Время GPU").font(.caption2).foregroundStyle(.secondary)
                } else if state.metric == .cpu {
                    Text("% одного ядра").font(.caption2).foregroundStyle(.secondary)
                }
            }
            if state.details.processes.isEmpty {
                Text(state.details.reading ? "Собираю данные…" : state.details.available
                     ? "Пока нет активных процессов" : "macOS не предоставляет данные по процессам")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(state.details.processes) { process in
                    HStack {
                        Text(process.name.title).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 10)
                        Text(process.value).monospacedDigit()
                    }
                    .font(.caption)
                    .contentShape(Rectangle())
                    .accessibilityElement(children: .combine)
                    .help(process.name.help)
                }
            }
        }
    }
}
