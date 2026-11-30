import AppKit

struct MetricBadge: Equatable {
    static let height: CGFloat = 22
    static let spacing: CGFloat = 2

    let metric: MenuMetric
    let format: ProcessorReadings
    let reading: String

    var width: CGFloat { metric.isProcessor && format == .both ? 63 : 34 }
    var valueFont: NSFont {
        .monospacedDigitSystemFont(ofSize: metric == .memoryPressure ? 9.5 : 10, weight: .bold)
    }

    static func image(for badges: [Self]) -> NSImage {
        let width = badges.reduce(0) { $0 + $1.width } + CGFloat(max(0, badges.count - 1)) * spacing
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for badge in badges {
                badge.draw(in: NSRect(x: x, y: 0, width: badge.width, height: height))
                x += badge.width + spacing
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private func draw(in rect: NSRect) {
        let symbol = NSImage(systemSymbolName: metric.icon, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 7.5, weight: .semibold))
        let heading = NSAttributedString(string: metric.shortTitle, attributes: [
            .font: NSFont.systemFont(ofSize: 7, weight: .semibold),
            .foregroundColor: NSColor.black.withAlphaComponent(0.76),
            .kern: 0.18
        ])
        let value = NSAttributedString(string: reading, attributes: [
            .font: valueFont,
            .foregroundColor: NSColor.black
        ])

        NSColor.black.withAlphaComponent(0.47).setStroke()
        let frame = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.5, yRadius: 4.5)
        frame.lineWidth = 0.75
        frame.stroke()

        let iconWidth = symbol.map { $0.size.width + 1.5 } ?? 0
        let left = rect.midX - (heading.size().width + iconWidth) / 2
        if let symbol {
            symbol.draw(at: NSPoint(x: left, y: 15.5 - symbol.size.height / 2),
                        from: .zero, operation: .sourceOver, fraction: 0.76)
        }
        heading.draw(at: NSPoint(x: left + iconWidth, y: 15.5 - heading.size().height / 2))
        value.draw(at: NSPoint(x: rect.midX - value.size().width / 2, y: 7 - value.size().height / 2))
    }
}
