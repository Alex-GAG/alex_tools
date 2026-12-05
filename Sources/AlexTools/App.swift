import AppKit
import SwiftUI

@main
struct AlexToolsApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
enum AppArtwork {
    static let brand = Bundle.main.url(forResource: "BrandIcon", withExtension: "png").flatMap(NSImage.init(contentsOf:))

    static func tray() -> NSImage? {
        let image = NSImage(size: NSSize(width: 17, height: 17))
        for variant in ["TrayIcon", "TrayIcon@2x"] {
            guard let url = Bundle.main.url(forResource: variant, withExtension: "png"),
                  let data = try? Data(contentsOf: url),
                  let representation = NSBitmapImageRep(data: data) else { continue }
            representation.size = image.size
            image.addRepresentation(representation)
        }
        guard image.isValid else {
            return NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "AlexTools")
        }
        image.isTemplate = true
        image.accessibilityDescription = "AlexTools"
        return image
    }
}

private final class HiddenIconsPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private var item: NSStatusItem?
    private var dividerItem: NSStatusItem?
    private var window: NSWindow?
    private var permissionWindow: NSWindow?
    private var iconPopover: NSPopover?
    private var iconPanel: NSPanel?
    private var outsideIconClick: Any?
    private var localIconClick: Any?
    private var iconClickSession: UUID?
    private lazy var store = ProxyStore()
    private let localNetwork = LocalNetworkAccess()
    private let screenshots = ScreenshotController()
    private let mouse = MouseController()
    private let menuBar = MenuBarController()
    private let tunnels = SSHTunnelController()
    private let settingsNavigation = SettingsNavigation()
    private var passedStartup = false
    private var wantsSettings = false
    private var refresh: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let defaults = UserDefaults.standard
        defaults.register(defaults: ["showInMenuBar": true])
        installApplicationMenu()
        setMenuBarVisibility(defaults.bool(forKey: "showInMenuBar"))
        installIconDivider()
        screenshots.canCapture = { [weak self] in self?.passedStartup == true }
        screenshots.start()
        mouse.onRecordingChanged = { [weak self] isRecording in
            if isRecording { self?.screenshots.beginRecordingShortcut() }
            else { self?.screenshots.endRecordingShortcut() }
        }
        mouse.refresh()
        menuBar.openIconPanel = { [weak self] in self?.showAllIcons() }
        menuBar.dividerIsVisible = { [weak self] in
            self?.dividerItem?.isVisible == true && self?.dividerItem?.button?.window?.isVisible == true
        }
        menuBar.start()
        tunnels.start()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.mouse.refresh()
                self.menuBar.tick()
                if self.passedStartup { self.store.collectTraffic() }
            }
        }
        timer.tolerance = 0.4
        RunLoop.main.add(timer, forMode: .common)
        refresh = timer

        let firstLaunch = !defaults.bool(forKey: "didLaunch")
        wantsSettings = firstLaunch || !defaults.bool(forKey: "showInMenuBar")
        localNetwork.statusChanged = { [weak self] status in self?.updateLocalNetwork(status) }
        if #available(macOS 15.0, *), firstLaunch {
            showPermissionWindow()
        }
        localNetwork.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        localNetwork.refresh()
        if localNetwork.status == .granted {
            showSettings()
        } else {
            wantsSettings = true
            showPermissionWindow()
        }
        return false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if passedStartup { localNetwork.refresh() }
        screenshots.refreshPermission()
        screenshots.refreshShortcutAvailability()
        mouse.refresh()
        menuBar.tick()
    }

    func applicationWillTerminate(_ notification: Notification) {
        refresh?.invalidate()
        localNetwork.stop()
        mouse.stop()
        stopWatchingIconClicks()
        menuBar.stop()
        tunnels.stop()
        screenshots.stop()
        if passedStartup { store.collectTraffic() }
    }

    func setMenuBarVisibility(_ visible: Bool) {
        if visible {
            if item == nil {
                let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
                statusItem.button?.image = AppArtwork.tray()
                statusItem.button?.toolTip = "AlexTools"
                statusItem.menu = makeMenu()
                item = statusItem
            }
            NSApp.setActivationPolicy(.accessory)
        } else {
            if iconPopover != nil, menuBar.iconPanelScope == .all { closeIconPanel() }
            if let item { NSStatusBar.system.removeStatusItem(item) }
            item = nil
            NSApp.setActivationPolicy(.regular)
        }
    }

    private func installIconDivider() {
        let divider = NSStatusBar.system.statusItem(withLength: 15)
        divider.autosaveName = "AlexTools.HiddenIcons"
        let line = NSImage(size: NSSize(width: 5, height: 17), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 1.5, yRadius: 1.5).fill()
            return true
        }
        line.isTemplate = true
        divider.button?.image = line
        divider.button?.toolTip = "Скрытые значки"
        divider.button?.setAccessibilityLabel("Скрытые значки")
        divider.button?.target = self
        divider.button?.action = #selector(toggleHiddenIcons)
        divider.isVisible = true
        dividerItem = divider
    }

    @objc private func showSettings() {
        guard passedStartup else {
            wantsSettings = true
            showPermissionWindow()
            return
        }

        if window == nil {
            let settings = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 920, height: 639),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false
            )
            settings.title = "AlexTools — Настройки"
            settings.titleVisibility = .hidden
            settings.titlebarAppearsTransparent = true
            settings.isMovableByWindowBackground = true
            settings.isReleasedWhenClosed = false
            settings.delegate = self
            settings.contentViewController = NSHostingController(
                rootView: SettingsView(store: store, localNetwork: localNetwork, screenshots: screenshots, mouse: mouse,
                                       menuBar: menuBar, tunnels: tunnels, navigation: settingsNavigation)
            )
            settings.contentMinSize = NSSize(width: 800, height: 500)
            settings.setFrameAutosaveName("AlexTools.Settings")
            if !settings.setFrameUsingName("AlexTools.Settings") { settings.center() }
            window = settings
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        menuBar.isInspecting = settingsNavigation.page == .menuBar
        menuBar.tick()
    }

    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSWindow, closing === iconPanel {
            stopWatchingIconClicks()
            iconPanel = nil
            menuBar.setIconPanel(nil)
        } else {
            menuBar.isInspecting = false
        }
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closing = notification.object as? NSPopover, closing === iconPopover else { return }
        iconPopover = nil
        menuBar.setIconPanel(nil)
    }

    @objc private func showAllIcons() {
        // Status menu actions can run while AppKit is still tracking the menu.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.presentIconPanel(.all, anchor: self.item?.button ?? self.dividerItem?.button)
        }
    }

    @objc private func toggleHiddenIcons() {
        if menuBar.iconPanelScope == .hidden {
            closeIconPanel()
        } else {
            presentIconPanel(.hidden, anchor: dividerItem?.button)
        }
    }

    private func presentIconPanel(_ scope: MenuBarIconScope, anchor: NSStatusBarButton?) {
        if menuBar.iconPanelScope == scope {
            iconPanel?.makeKeyAndOrderFront(nil)
            return
        }
        closeIconPanel()
        let close: () -> Void = { [weak self] in self?.closeIconPanel() }
        let openSettings: () -> Void = { [weak self] in
            self?.closeIconPanel()
            self?.settingsNavigation.page = .menuBar
            self?.showSettings()
        }
        menuBar.setIconPanel(scope)
        if scope == .hidden {
            showHiddenIconStrip(anchor: anchor, close: close, openSettings: openSettings)
            return
        }

        let host = NSHostingController(rootView: MenuBarIconPanel(controller: menuBar, close: close,
                                                                 openSettings: openSettings))
        let contentSize = NSSize(width: 420, height: 406)
        if let anchor, anchor.window?.isVisible == true {
            let popover = NSPopover()
            popover.behavior = .applicationDefined
            popover.animates = false
            popover.delegate = self
            popover.contentViewController = host
            popover.contentSize = contentSize
            iconPopover = popover
            popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
            if popover.isShown { return }
            iconPopover = nil
        }

        let frame = NSRect(origin: .zero, size: contentSize)
        let panel = NSPanel(contentRect: frame, styleMask: [.titled, .closable, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = scope.title
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.contentViewController = host
        if let visible = (window?.screen ?? NSScreen.main)?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: visible.maxX - panel.frame.width - 16, y: visible.maxY - 12))
        }
        iconPanel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    private func showHiddenIconStrip(anchor: NSStatusBarButton?, close: @escaping () -> Void,
                                     openSettings: @escaping () -> Void) {
        let count = menuBar.icons.filter { $0.bundleID.map(menuBar.panelHiddenOwners.contains) == true }.count
        let size = HiddenMenuBarIconStrip.size(itemCount: count + menuBar.panelHiddenMetrics.count)
        let panel = HiddenIconsPanel(contentRect: NSRect(origin: .zero, size: size),
                                     styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
        panel.title = MenuBarIconScope.hidden.title
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.contentViewController = NSHostingController(rootView: HiddenMenuBarIconStrip(
            controller: menuBar, close: close, openSettings: openSettings,
            openMetric: { [weak self, weak panel, weak anchor] metric in
                guard let self, let panel, let screen = panel.screen ?? NSScreen.main else { return }
                let position = anchor.flatMap { button in
                    button.window?.convertToScreen(button.convert(button.bounds, to: nil))
                } ?? NSRect(x: panel.frame.midX, y: panel.frame.maxY, width: 0, height: 0)
                close()
                self.menuBar.showMetricDetails(metric, below: position, on: screen)
            },
            requestQuit: { [weak self] in self?.confirmQuitFromIconStrip() },
            resize: { [weak self, weak panel, weak anchor] size in
                guard let self, let panel else { return }
                self.positionHiddenIconStrip(panel, size: size, anchor: anchor)
            }
        ))
        iconPanel = panel
        positionHiddenIconStrip(panel, size: size, anchor: anchor)
        panel.makeKeyAndOrderFront(nil)
        watchIconClicks(in: panel, anchor: anchor)
    }

    private func confirmQuitFromIconStrip() {
        closeIconPanel()
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Выйти из AlexTools?"
        alert.informativeText = "Работа утилиты завершится, и её значки исчезнут из строки меню."
        alert.addButton(withTitle: "Отмена").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Выйти").hasDestructiveAction = true
        if alert.runModal() == .alertSecondButtonReturn {
            NSApp.terminate(nil)
        }
    }

    private func positionHiddenIconStrip(_ panel: NSPanel, size: NSSize, anchor: NSStatusBarButton?) {
        panel.setContentSize(size)
        guard let screen = anchor?.window?.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let anchorFrame = anchor.flatMap { button in
            button.window?.convertToScreen(button.convert(button.bounds, to: nil))
        }
        let right = visible.maxX - 8
        let x = min(max(visible.minX + 8, (anchorFrame?.maxX ?? right) - size.width), right - size.width)
        let y = min(visible.maxY, anchorFrame?.minY ?? visible.maxY) - 6
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: y))
    }

    private func watchIconClicks(in strip: NSWindow, anchor: NSStatusBarButton?) {
        stopWatchingIconClicks()
        let session = UUID()
        iconClickSession = session
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        outsideIconClick = NSEvent.addGlobalMonitorForEvents(matching: buttons) { [weak self, weak anchor, weak strip] _ in
            let point = NSEvent.mouseLocation
            DispatchQueue.main.async {
                guard let self, self.iconClickSession == session else { return }
                if strip?.frame.contains(point) == true { return }
                if let anchor, let window = anchor.window,
                   window.convertToScreen(anchor.convert(anchor.bounds, to: nil)).contains(point) { return }
                self.closeIconPanel()
            }
        }
        localIconClick = NSEvent.addLocalMonitorForEvents(matching: buttons) { [weak self, weak strip, weak anchor] event in
            if let strip, event.window === strip { return event }
            if let anchorWindow = anchor?.window, event.window === anchorWindow { return event }
            guard let self, self.iconClickSession == session else { return event }
            self.closeIconPanel()
            return event
        }
    }

    private func stopWatchingIconClicks() {
        if let outsideIconClick { NSEvent.removeMonitor(outsideIconClick) }
        if let localIconClick { NSEvent.removeMonitor(localIconClick) }
        outsideIconClick = nil
        localIconClick = nil
        iconClickSession = nil
    }

    private func closeIconPanel() {
        iconPopover?.close()
        iconPanel?.close()
    }

    private func updateLocalNetwork(_ status: LocalNetworkStatus) {
        switch status {
        case .checking:
            break
        case .denied, .unavailable:
            if passedStartup {
                store.setNetworkAccess(false)
            } else {
                wantsSettings = true
                showPermissionWindow()
            }
        case .granted:
            let shouldShowSettings = wantsSettings || permissionWindow?.isVisible == true
            passedStartup = true
            wantsSettings = false
            UserDefaults.standard.set(true, forKey: "didLaunch")
            permissionWindow?.orderOut(nil)
            store.setNetworkAccess(true)
            if shouldShowSettings { showSettings() }
        }
    }

    private func showPermissionWindow() {
        if permissionWindow == nil {
            let accessWindow = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 415, height: 285),
                styleMask: [.titled, .closable], backing: .buffered, defer: false
            )
            accessWindow.title = "AlexTools — Разрешение"
            accessWindow.isReleasedWhenClosed = false
            accessWindow.contentViewController = NSHostingController(rootView: LocalNetworkPermissionWindow(access: localNetwork))
            accessWindow.center()
            permissionWindow = accessWindow
        }
        NSApp.activate(ignoringOtherApps: true)
        permissionWindow?.makeKeyAndOrderFront(nil)
    }

    private func installApplicationMenu() {
        let menuBar = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = makeMenu()
        menuBar.addItem(appItem)

        let edit = NSMenu(title: "Правка")
        edit.addItem(withTitle: "Отменить", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Повторить", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Вырезать", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Копировать", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Вставить", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Выбрать всё", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = edit
        menuBar.addItem(editItem)
        NSApp.mainMenu = menuBar
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "AlexTools")
        let settings = menu.addItem(withTitle: "Настройки…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(withTitle: "Все значки строки меню…", action: #selector(showAllIcons), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Скриншот всего экрана", action: #selector(captureScreen), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Скриншот области", action: #selector(captureRegion), keyEquivalent: "").target = self
        menu.addItem(.separator())
        let quit = menu.addItem(withTitle: "Выйти из AlexTools", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        return menu
    }

    @objc private func captureScreen() { screenshots.capture(.screen) }
    @objc private func captureRegion() { screenshots.capture(.region) }
}
