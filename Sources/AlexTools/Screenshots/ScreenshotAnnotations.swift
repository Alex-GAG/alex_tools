import AppKit
import CoreImage

enum ScreenshotTool: String, CaseIterable {
    case select, crop, line, arrow, pen, highlight, rectangle, filledRectangle, oval, text, number, stamp, blur, redact

    var title: String {
        switch self {
        case .select: return "Выделить и переместить"
        case .crop: return "Обрезать"
        case .line: return "Линия"
        case .arrow: return "Стрелка"
        case .pen: return "Карандаш"
        case .highlight: return "Маркер"
        case .rectangle: return "Прямоугольник"
        case .filledRectangle: return "Залитый прямоугольник"
        case .oval: return "Эллипс"
        case .text: return "Текст"
        case .number: return "Нумерация"
        case .stamp: return "Значок"
        case .blur: return "Размытие"
        case .redact: return "Скрыть данные"
        }
    }

    var icon: String {
        switch self {
        case .select: return "cursorarrow"
        case .crop: return "crop"
        case .line: return "line.diagonal"
        case .arrow: return "arrow.up.right"
        case .pen: return "pencil.tip"
        case .highlight: return "highlighter"
        case .rectangle: return "rectangle"
        case .filledRectangle: return "rectangle.fill"
        case .oval: return "oval"
        case .text: return "textformat"
        case .number: return "1.circle"
        case .stamp: return "star.circle"
        case .blur: return "drop"
        case .redact: return "eye.slash"
        }
    }

    var isMask: Bool { self == .redact || self == .blur }
}

enum ScreenshotStamp: String, CaseIterable {
    case check = "✓", cross = "×", star = "★", attention = "!"

    var title: String {
        switch self {
        case .check: return "Галочка"
        case .cross: return "Крестик"
        case .star: return "Звезда"
        case .attention: return "Восклицательный знак"
        }
    }
}

struct ScreenshotMark: Identifiable {
    let id: UUID
    var tool: ScreenshotTool
    var points: [CGPoint]
    var color: NSColor
    var width: CGFloat
    var size: CGFloat
    var text: String

    init(id: UUID = UUID(), tool: ScreenshotTool, points: [CGPoint], color: NSColor,
         width: CGFloat, size: CGFloat, text: String = "") {
        self.id = id
        self.tool = tool
        self.points = points
        self.color = color
        self.width = width
        self.size = size
        self.text = text
    }

    var origin: CGPoint { points.first ?? .zero }

    var frame: CGRect {
        if tool == .number || tool == .stamp {
            return CGRect(x: origin.x - size, y: origin.y - size, width: size * 2, height: size * 2)
        }
        if tool == .text {
            let measured = (text as NSString).boundingRect(with: CGSize(width: 30_000, height: 30_000),
                                                          options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                          attributes: [.font: font])
            return CGRect(origin: origin, size: CGSize(width: ceil(measured.width) + 2, height: ceil(measured.height) + 2))
        }
        guard let last = points.last else { return .zero }
        if tool != .pen && tool != .highlight { return Self.rect(origin, last) }
        return points.reduce(CGRect(origin: origin, size: .zero)) { bounds, point in
            bounds.union(CGRect(origin: point, size: .zero))
        }
    }

    var font: NSFont { .systemFont(ofSize: size, weight: .semibold) }

    func moved(by offset: CGPoint) -> ScreenshotMark {
        var mark = self
        mark.points = points.map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y) }
        return mark
    }

    func hits(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        let padding = max(width / 2, tolerance)
        guard frame.insetBy(dx: -padding, dy: -padding).contains(point) else { return false }
        switch tool {
        case .line, .arrow, .pen, .highlight:
            if points.count == 1 { return hypot(origin.x - point.x, origin.y - point.y) <= padding }
            return zip(points, points.dropFirst()).contains { start, end in
                let dx = end.x - start.x
                let dy = end.y - start.y
                let squared = dx * dx + dy * dy
                let position = squared > 0 ? min(1, max(0, ((point.x - start.x) * dx + (point.y - start.y) * dy) / squared)) : 0
                return hypot(point.x - start.x - dx * position, point.y - start.y - dy * position) <= padding
            }
        default: return true
        }
    }

    private static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}

enum ScreenshotRenderer {
    static func blurred(_ image: CGImage) -> CGImage? {
        let source = CIImage(cgImage: image)
        let radius = max(26, CGFloat(min(image.width, image.height)) * 0.045)
        let filtered = source.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
            .cropped(to: source.extent)
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(filtered, from: source.extent)
    }

    static func render(_ source: CGImage, marks: [ScreenshotMark], blur: CGImage?) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: source.width, height: source.height,
                                      bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ScreenshotFailure.encode
        }
        context.translateBy(x: 0, y: CGFloat(source.height))
        context.scaleBy(x: 1, y: -1)
        draw(source, marks: marks, blur: blur, in: context)
        guard let image = context.makeImage() else { throw ScreenshotFailure.encode }
        return image
    }

    // Coordinates for both the canvas and the output are measured from the upper-left pixel.
    static func draw(_ image: CGImage, marks: [ScreenshotMark], blur: CGImage?, in context: CGContext) {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.saveGState()
        context.clip(to: bounds)
        drawImage(image, in: bounds, context: context)

        // Blur samples the original image. Apply every opaque mask after blur so a later tool cannot reveal it.
        for mark in marks where mark.tool == .blur {
            context.saveGState()
            context.clip(to: mark.frame.integral)
            if let blur { drawImage(blur, in: bounds, context: context) }
            else { context.setFillColor(NSColor.black.cgColor); context.fill(mark.frame.integral) }
            context.restoreGState()
        }
        for mark in marks where mark.tool == .redact {
            context.saveGState()
            context.setShouldAntialias(false)
            context.setBlendMode(.copy)
            context.setFillColor(NSColor.black.cgColor)
            context.fill(mark.frame.integral)
            context.restoreGState()
        }
        for mark in marks where !mark.tool.isMask { draw(mark, in: context) }
        context.restoreGState()
    }

    private static func drawImage(_ image: CGImage, in bounds: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: bounds)
        context.restoreGState()
    }

    private static func draw(_ mark: ScreenshotMark, in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        let color = mark.color.usingColorSpace(.sRGB) ?? .systemRed
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        context.setLineWidth(mark.width)

        switch mark.tool {
        case .rectangle:
            context.stroke(mark.frame)
        case .filledRectangle:
            context.fill(mark.frame)
        case .oval:
            context.strokeEllipse(in: mark.frame)
        case .pen, .highlight, .line, .arrow:
            if mark.tool == .highlight { context.setAlpha(0.35) }
            context.beginPath()
            context.move(to: mark.origin)
            context.addLines(between: mark.points)
            if mark.points.count == 1 {
                context.addLine(to: CGPoint(x: mark.origin.x + 0.1, y: mark.origin.y))
            }
            if mark.tool == .arrow, let tip = mark.points.last {
                let angle = atan2(tip.y - mark.origin.y, tip.x - mark.origin.x)
                let length = min(hypot(tip.x - mark.origin.x, tip.y - mark.origin.y) * 0.58,
                                 max(mark.width * 3.6, mark.size * 0.65))
                for side in [-0.55, 0.55] {
                    context.move(to: tip)
                    context.addLine(to: CGPoint(x: tip.x - length * cos(angle + side),
                                                y: tip.y - length * sin(angle + side)))
                }
            }
            context.strokePath()
        case .number, .stamp:
            context.fillEllipse(in: mark.frame)
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.8).cgColor)
            context.setLineWidth(max(1, mark.size / 12))
            context.strokeEllipse(in: mark.frame)
            let font = NSFont.monospacedDigitSystemFont(ofSize: mark.size * (mark.text.count > 2 ? 0.78 : 1.05), weight: .bold)
            let foreground: NSColor = color.brightnessForScreenshot > 0.59 ? .black : .white
            drawText(mark.text, font: font, color: foreground, at: mark.origin, centered: true, context: context)
        case .text:
            let shadow: CGFloat = max(1, mark.size / 16)
            let outline: NSColor = color.brightnessForScreenshot > 0.59 ? .black : .white
            context.setShadow(offset: CGSize(width: 0, height: shadow), blur: shadow * 2,
                              color: outline.withAlphaComponent(0.9).cgColor)
            drawText(mark.text, font: mark.font, color: color, at: mark.origin, centered: false, context: context)
        case .blur, .redact, .select, .crop:
            break
        }
    }

    private static func drawText(_ text: String, font: NSFont, color: NSColor, at point: CGPoint,
                                 centered: Bool, context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let style: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let string = text as NSString
        let size = string.size(withAttributes: style)
        let origin = centered ? CGPoint(x: point.x - size.width / 2, y: point.y - size.height / 2) : point
        string.draw(at: origin, withAttributes: style)
    }
}

private extension NSColor {
    var brightnessForScreenshot: CGFloat {
        0.2126 * redComponent + 0.7152 * greenComponent + 0.0722 * blueComponent
    }
}
