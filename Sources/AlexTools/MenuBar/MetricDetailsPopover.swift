import AppKit
import SwiftUI

@MainActor
private final class MetricDetailsPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class MetricDetailsPopover {
    private weak var button: NSStatusBarButton?
    private var badges: [MetricBadge] = []
    private var values = SystemMetrics()
    private var history: [MetricHistoryPoint] = []
    private var state: MetricDetailsState?
    private var panel: NSPanel?
    private var pinned = false
    private var hover: (metric: MenuMetric, time: ContinuousClock.Instant)?
    private var departure: ContinuousClock.Instant?
    private var suppressHover = false
    private var lastPointer: NSPoint?
    private var timer: Timer?
    private var localMonitor: Any?
    private var outsideMonitor: Any?
    private var detailsTask: Task<Void, Never>?
    var didOpen: (() -> Void)?

    var selectedMetric: MenuMetric? { state?.metric }

    func update(button: NSStatusBarButton?, badges: [MetricBadge], values: SystemMetrics,
                history: [MetricHistoryPoint]) {
        self.button = button
        self.badges = badges
        self.values = values
        self.history = history
        if let state {
            if state.values != values { state.values = values }
            state.history = history
        }
        if badges.isEmpty && (panel == nil || pinned) {
            timer?.invalidate()
            timer = nil
            lastPointer = nil
            return
        }
        guard timer == nil else { return }
        // A remote menu bar item does not always receive AppKit tracking events.
        let timer = Timer(timeInterval: 0.16, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackHover() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func activate(_ sender: NSStatusBarButton) {
        button = sender
        guard let metric = metric(at: NSEvent.mouseLocation) ?? selectedMetric ?? badges.first?.metric else { return }
        if pinned && metric == selectedMetric {
            close()
            return
        }
        show(metric, pinned: true)
    }

    func stop() {
        close()
        timer?.invalidate()
        timer = nil
        suppressHover = false
        lastPointer = nil
    }

    private func trackHover() {
        guard !pinned else { return }
        let point = NSEvent.mouseLocation
        guard lastPointer != point || hover != nil || departure != nil else { return }
        lastPointer = point
        let now = ContinuousClock.now
        let target = metric(at: point)
        if let target {
            departure = nil
            guard !suppressHover else { return }
            if target == selectedMetric { hover = nil; return }
            if let hover, hover.metric == target {
                if now - hover.time >= .milliseconds(360) { show(target, pinned: false) }
            } else {
                hover = (target, now)
            }
        } else {
            hover = nil
            suppressHover = false
            if let panel, !panel.frame.contains(point) {
                if let departure, now - departure >= .milliseconds(350) {
                    close()
                } else if departure == nil {
                    departure = now
                }
            } else {
                departure = nil
            }
        }
    }

    private func buttonRect() -> NSRect? {
        guard let button, let window = button.window, window.isVisible else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func badgeRects(in buttonRect: NSRect) -> [(MenuMetric, NSRect)] {
        let width = badges.reduce(CGFloat(0)) { $0 + $1.width }
            + CGFloat(max(0, badges.count - 1)) * MetricBadge.spacing
        var x = buttonRect.midX - width / 2
        return badges.map { badge in
            let region = NSRect(x: x - MetricBadge.spacing / 2, y: buttonRect.minY,
                                width: badge.width + MetricBadge.spacing, height: buttonRect.height)
            x += badge.width + MetricBadge.spacing
            return (badge.metric, region)
        }
    }

    private func metric(at point: NSPoint) -> MenuMetric? {
        guard let rect = buttonRect(), rect.contains(point) else { return nil }
        return badgeRects(in: rect).first { $0.1.contains(point) }?.0
    }

    private func show(_ metric: MenuMetric, pinned: Bool) {
        if selectedMetric == metric, let panel {
            self.pinned = pinned
            if pinned { panel.makeKeyAndOrderFront(nil) }
            return
        }
        guard let rect = buttonRect(), let badge = badgeRects(in: rect).first(where: { $0.0 == metric })?.1,
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) }) ?? button?.window?.screen else { return }
        present(metric, below: badge, on: screen, pinned: pinned)
    }

    func present(_ metric: MenuMetric, below anchor: NSRect, on screen: NSScreen, pinned: Bool = true) {
        close()
        suppressHover = false
        self.pinned = pinned
        let state = MetricDetailsState(metric: metric, values: values, history: history)
        self.state = state
        let bounds = screen.visibleFrame
        let width: CGFloat = 330
        let height = min(metric == .cpu ? 450 : 326, bounds.height - 16)
        let x = min(max(anchor.midX - width / 2, bounds.minX + 8), bounds.maxX - width - 8)
        let y = min(anchor.minY, bounds.maxY) - height - 4
        let panel = MetricDetailsPanel(contentRect: NSRect(x: x, y: y, width: width, height: height),
                                       styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = metric.title
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        let content = MetricDetailsView(state: state) { [weak self] in
            self?.close()
        }
        panel.contentView = NSHostingView(rootView: content.frame(width: width, height: height))
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: false)
        self.panel = panel
        if pinned { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
        watchOutsideClicks()
        didOpen?()
        let sampler = MetricDetailsSampler()
        detailsTask = Task(priority: .utility) { [weak state] in
            while !Task.isCancelled {
                let details = await sampler.sample(metric)
                guard !Task.isCancelled, let state else { return }
                state.details = details
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private func watchOutsideClicks() {
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            self?.closeIfOutside()
            return event
        }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            Task { @MainActor in self?.closeIfOutside() }
        }
    }

    private func closeIfOutside() {
        let point = NSEvent.mouseLocation
        if panel?.frame.contains(point) == true || metric(at: point) != nil { return }
        close()
    }

    private func close() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        localMonitor = nil
        outsideMonitor = nil
        detailsTask?.cancel()
        detailsTask = nil
        panel?.orderOut(nil)
        panel = nil
        state = nil
        pinned = false
        hover = nil
        departure = nil
        suppressHover = metric(at: NSEvent.mouseLocation) != nil
        if badges.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }
}
