import AppKit
import SwiftUI

struct ScreenshotPalette: View {
    private struct Swatch: Identifiable {
        let name: String
        let hex: UInt32
        var id: UInt32 { hex }
    }

    private static let swatches: [Swatch] = [
        .init(name: "Графитовый", hex: 0x161922), .init(name: "Белый", hex: 0xFFFFFF),
        .init(name: "Серый", hex: 0x64748B), .init(name: "Красный", hex: 0xE64255),
        .init(name: "Оранжевый", hex: 0xF17825), .init(name: "Жёлтый", hex: 0xF1C62F),
        .init(name: "Зелёный", hex: 0x27A569), .init(name: "Бирюзовый", hex: 0x169EAA),
        .init(name: "Голубой", hex: 0x1F89E8), .init(name: "Синий", hex: 0x3456D6),
        .init(name: "Фиолетовый", hex: 0x9E30F2), .init(name: "Розовый", hex: 0xDD519E)
    ]

    private let selected: UInt32?
    let choose: (Color) -> Void
    @ViewState private var hex: String

    private var parsed: UInt32? {
        var input = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.hasPrefix("#") { input.removeFirst() }
        guard input.utf8.count == 6, input.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        return UInt32(input, radix: 16)
    }

    init(color: Color, choose: @escaping (Color) -> Void) {
        self.choose = choose
        if let rgb = NSColor(color).usingColorSpace(.sRGB) {
            let red = UInt32((rgb.redComponent * 255).rounded().clampedToChannel)
            let green = UInt32((rgb.greenComponent * 255).rounded().clampedToChannel)
            let blue = UInt32((rgb.blueComponent * 255).rounded().clampedToChannel)
            selected = (red << 16) | (green << 8) | blue
        } else {
            selected = nil
        }
        _hex = State(initialValue: selected.map { String(format: "#%06X", $0) } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Цвет пометки").font(.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(26), spacing: 8), count: 6), spacing: 8) {
                ForEach(Self.swatches) { swatch in
                    Button { apply(swatch.hex) } label: {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Self.color(swatch.hex))
                            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Palette.line) }
                            .overlay {
                                if selected == swatch.hex {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(swatch.hex == 0xFFFFFF || swatch.hex == 0xF1C62F ? .black : .white)
                                }
                            }
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(swatch.name)
                    .accessibilityAddTraits(selected == swatch.hex ? .isSelected : [])
                    .help(swatch.name)
                }
            }
            HStack(spacing: 8) {
                TextField("#RRGGBB", text: $hex)
                    .font(.system(.callout, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Код цвета HEX")
                    .onSubmit { if let parsed { apply(parsed) } }
                Button("Применить") { if let parsed { apply(parsed) } }
                    .disabled(parsed == nil)
            }
        }
        .frame(width: 197)
        .padding(14)
    }

    private func apply(_ value: UInt32) { choose(Self.color(value)) }

    private static func color(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255)
    }
}

private extension CGFloat {
    var clampedToChannel: CGFloat { Swift.min(255, Swift.max(0, self)) }
}
