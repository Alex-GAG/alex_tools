import AppKit
import ScreenCaptureKit

struct ScreenTarget {
    let screen: NSScreen
    let id: CGDirectDisplayID
    let frame: CGRect

    init?(_ screen: NSScreen) {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        self.screen = screen
        id = number.uint32Value
        frame = screen.frame
    }

    static var underPointer: ScreenTarget? {
        let point = NSEvent.mouseLocation
        return (NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) } ?? NSScreen.main)
            .flatMap(ScreenTarget.init)
    }
}

struct ScreenSnapshot {
    let target: ScreenTarget
    let image: CGImage
}

enum ScreenshotCapture {
    @MainActor
    static func snapshots(of targets: [ScreenTarget], excluding windowNumbers: Set<Int>) async throws -> [ScreenSnapshot] {
        var snapshots: [ScreenSnapshot] = []
        if #available(macOS 14.0, *) {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let excluded = content.windows.filter { windowNumbers.contains(Int($0.windowID)) }
            for target in targets {
                guard let display = content.displays.first(where: { $0.displayID == target.id }) else { continue }
                let filter = SCContentFilter(display: display, excludingWindows: excluded)
                if #available(macOS 14.2, *) { filter.includeMenuBar = true }
                let configuration = SCStreamConfiguration()
                configuration.width = max(1, Int((filter.contentRect.width * CGFloat(filter.pointPixelScale)).rounded()))
                configuration.height = max(1, Int((filter.contentRect.height * CGFloat(filter.pointPixelScale)).rounded()))
                configuration.showsCursor = false
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                snapshots.append(ScreenSnapshot(target: target, image: image))
            }
        } else {
            for target in targets {
                guard let image = CGDisplayCreateImage(target.id) else { continue }
                snapshots.append(ScreenSnapshot(target: target, image: image))
            }
        }
        guard !snapshots.isEmpty else { throw ScreenshotFailure.noDisplay }
        return snapshots
    }

    static func wasDenied(_ error: Error) -> Bool {
        (error as? SCStreamError)?.code == .userDeclined
    }
}

@MainActor
final class ScreenshotRegionSelector {
    struct Result {
        let snapshot: ScreenSnapshot
        let rect: CGRect
    }

    private var panels: [NSWindow] = []
    private var callback: ((Result?) -> Void)?

    func begin(on snapshots: [ScreenSnapshot], completion: @escaping (Result?) -> Void) {
        callback = completion
        for snapshot in snapshots {
            let frame = snapshot.target.frame
            let panel = SelectionWindow(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                        backing: .buffered, defer: false)
            let content = SelectionSurface(size: frame.size, image: snapshot.image)
            content.onSelection = { [weak self] rect in
                self?.finish(Result(snapshot: snapshot, rect: rect))
            }
            content.onCancel = { [weak self] in self?.finish(nil) }
            panel.contentView = content
            panel.hasShadow = false
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.level = .screenSaver
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            panel.setFrame(frame, display: false)
            panels.append(panel)
        }
        guard !panels.isEmpty else { finish(nil); return }
        for panel in panels { panel.orderFrontRegardless() }
        let keyPanel = panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels.first
        keyPanel?.makeKey()
        keyPanel?.makeFirstResponder(keyPanel?.contentView)
    }

    func finish(_ result: Result?) {
        for panel in panels { panel.orderOut(nil) }
        panels.removeAll()
        let finished = callback
        callback = nil
        finished?(result)
    }
}

private final class SelectionWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class SelectionSurface: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    var onSelection: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?
    private var anchor: CGPoint?
    private var selection: CGRect = .zero
    private let image: CGImage

    init(size: CGSize, image: CGImage) {
        self.image = image
        super.init(frame: CGRect(origin: .zero, size: size))
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() }
        else { super.keyDown(with: event) }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        anchor = point(event)
        selection = .zero
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) { updateSelection(to: point(event)) }

    override func mouseUp(with event: NSEvent) {
        updateSelection(to: point(event))
        if selection.width >= 3 && selection.height >= 3 { onSelection?(selection) }
        else { anchor = nil; selection = .zero; needsDisplay = true }
    }

    override func rightMouseDown(with event: NSEvent) { onCancel?() }

    override func draw(_ dirtyRect: NSRect) {
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: bounds)
            context.restoreGState()
        }
        let shade = NSBezierPath(rect: bounds)
        if !selection.isEmpty { shade.appendRect(selection) }
        shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.30).setFill()
        shade.fill()
        if !selection.isEmpty {
            let border = NSBezierPath(rect: selection)
            NSColor.white.setStroke()
            border.lineWidth = 1.5
            border.stroke()
        }
        let message = selection.isEmpty ? "Выделите область · Esc для отмены" :
            "\(Int(selection.width.rounded())) × \(Int(selection.height.rounded()))"
        let style: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 13, weight: .semibold),
                                                    .foregroundColor: NSColor.white]
        let size = (message as NSString).size(withAttributes: style)
        let pill = CGRect(x: (bounds.width - size.width) / 2 - 13, y: 25, width: size.width + 26, height: 32)
        NSColor.black.withAlphaComponent(0.76).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 10, yRadius: 10).fill()
        (message as NSString).draw(at: CGPoint(x: pill.minX + 13, y: pill.midY - size.height / 2), withAttributes: style)
    }

    private func point(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: min(max(0, point.x), bounds.width), y: min(max(0, point.y), bounds.height))
    }

    private func updateSelection(to point: CGPoint) {
        guard let anchor else { return }
        selection = CGRect(x: min(anchor.x, point.x), y: min(anchor.y, point.y),
                           width: abs(anchor.x - point.x), height: abs(anchor.y - point.y))
        needsDisplay = true
    }
}
