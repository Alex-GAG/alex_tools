import AppKit
import SwiftUI

@MainActor
final class ScreenshotController: ObservableObject {
    enum ShortcutIssue {
        case reservedByMacOS
        case unavailable

        var description: String {
            switch self {
            case .reservedByMacOS: "Сочетание занято macOS"
            case .unavailable: "Сочетание недоступно"
            }
        }
    }

    @Published private(set) var screenPermission: ScreenRecordingPermission = .unconfirmed
    @Published private(set) var shortcuts: [ScreenshotShortcutSlot: ScreenshotShortcut] = [:]
    @Published private(set) var shortcutIssues: [ScreenshotShortcutSlot: ShortcutIssue] = [:]
    @Published private(set) var busy = false

    var canCapture: (() -> Bool)?

    private let hotKeys = ScreenshotHotKeys()
    private let regionSelector = ScreenshotRegionSelector()
    private var preview: NSPanel?
    private var previewExpiry: Task<Void, Never>?
    private var notice: NSPanel?
    private var editors: [UUID: ScreenshotEditorWindow] = [:]
    private var askedForScreen = false
    private var recordingShortcuts = false

    func start() {
        refreshPermission()
        hotKeys.onCapture = { [weak self] mode in self?.capture(mode) }
        _ = hotKeys.start()
        for slot in ScreenshotShortcutSlot.allCases {
            shortcuts[slot] = slot.load()
        }
        refreshShortcutAvailability()
    }

    func stop() { hotKeys.stop() }

    func beginRecordingShortcut() {
        recordingShortcuts = true
        hotKeys.suspend()
    }

    func endRecordingShortcut() {
        guard recordingShortcuts else { return }
        recordingShortcuts = false
        refreshShortcutAvailability()
    }

    func refreshShortcutAvailability() {
        guard !recordingShortcuts, !shortcuts.isEmpty else { return }
        let systemBindings = ScreenshotHotKeys.systemBindings()
        var issues: [ScreenshotShortcutSlot: ShortcutIssue] = [:]
        for (slot, shortcut) in shortcuts {
            if systemBindings.contains(where: { $0.matches(shortcut) }) {
                hotKeys.unregister(slot)
                issues[slot] = .reservedByMacOS
            } else if !hotKeys.isRegistered(slot), !hotKeys.replace(slot, with: shortcut, previous: nil) {
                issues[slot] = .unavailable
            }
        }
        shortcutIssues = issues
    }

    func setShortcut(_ shortcut: ScreenshotShortcut, for slot: ScreenshotShortcutSlot) -> String? {
        if shortcuts.contains(where: { $0.key != slot && shortcut.matches($0.value) }) {
            return "Это сочетание уже назначено для скриншотов AlexTools."
        }
        if ScreenshotHotKeys.systemBindings().contains(where: { $0.matches(shortcut) }) {
            return "\(shortcut.label) занято macOS. Отключите или измените системное сочетание в настройках клавиатуры."
        }
        let previous = hotKeys.isRegistered(slot) ? shortcuts[slot] : nil
        guard hotKeys.replace(slot, with: shortcut, previous: previous) else {
            return "Сочетание занято системой или другим приложением. Выберите другое."
        }
        shortcuts[slot] = shortcut
        shortcutIssues.removeValue(forKey: slot)
        slot.save(shortcut)
        return nil
    }

    func removeAdditionalRegionShortcut() {
        let slot = ScreenshotShortcutSlot.additionalRegion
        hotKeys.unregister(slot)
        shortcuts.removeValue(forKey: slot)
        shortcutIssues.removeValue(forKey: slot)
        slot.save(nil)
    }

    func refreshPermission() {
        var permission = screenPermission
        permission.refresh(preflightGranted: CGPreflightScreenCaptureAccess())
        if permission != screenPermission { screenPermission = permission }
    }

    func requestPermission() {
        refreshPermission()
        guard screenPermission == .unconfirmed else { return }
        if !askedForScreen {
            askedForScreen = true
            if CGRequestScreenCaptureAccess() { screenPermission = .granted }
        } else {
            openScreenRecordingSettings()
        }
    }

    func openScreenRecordingSettings() {
        if let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(settings)
        }
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func capture(_ mode: ScreenshotMode) {
        guard !busy, let display = ScreenTarget.underPointer else { return }
        guard canCapture?() != false else {
            showNotice("Завершите настройку AlexTools перед первым снимком.", on: display.screen)
            return
        }
        refreshPermission()
        guard screenPermission != .unconfirmed else {
            showNotice("macOS не подтверждает доступ к экрану для этой сборки.", on: display.screen, showSettings: true)
            return
        }
        let hidden = Set([preview?.windowNumber, notice?.windowNumber].compactMap { $0 })
        dismissPreview()
        dismissNotice()
        let targets = mode == .screen ? [display] : NSScreen.screens.compactMap(ScreenTarget.init)
        busy = true
        Task { @MainActor [self] in
            do {
                // Let the status menu close, then freeze the displays before opening any selection panels.
                try await Task.sleep(nanoseconds: 100_000_000)
                let snapshots = try await ScreenshotCapture.snapshots(of: targets, excluding: hidden)
                screenPermission = .granted
                switch mode {
                case .screen:
                    guard let snapshot = snapshots.first else { throw ScreenshotFailure.noDisplay }
                    complete(snapshot.image, on: snapshot.target.screen)
                case .region:
                    regionSelector.begin(on: snapshots) { [weak self] selection in
                        self?.completeSelection(selection)
                    }
                }
            } catch {
                busy = false
                let preflightGranted = CGPreflightScreenCaptureAccess()
                if !preflightGranted || ScreenshotCapture.wasDenied(error) {
                    screenPermission.recordCaptureDenied(preflightGranted: preflightGranted)
                    showNotice("macOS не разрешила этой сборке захват экрана.", on: display.screen, showSettings: true)
                } else {
                    showNotice(error.localizedDescription, on: display.screen)
                }
            }
        }
    }

    private func completeSelection(_ selection: ScreenshotRegionSelector.Result?) {
        guard let selection else { busy = false; return }
        let snapshot = selection.snapshot
        guard let image = ScreenshotFiles.crop(snapshot.image, selection: selection.rect,
                                               displaySize: snapshot.target.frame.size) else {
            busy = false
            showNotice(ScreenshotFailure.capture.localizedDescription, on: snapshot.target.screen)
            return
        }
        complete(image, on: snapshot.target.screen)
    }

    private func complete(_ image: CGImage, on screen: NSScreen) {
        busy = false
        do {
            try ScreenshotFiles.copy(image)
            presentPreview(image, on: screen)
        } catch {
            presentPreview(image, on: screen)
            showNotice(error.localizedDescription, on: screen)
        }
    }

    private func presentPreview(_ image: CGImage, on screen: NSScreen) {
        dismissPreview()
        let created = Date()
        let content = ScreenshotPreview(
            image: image, dismiss: { [weak self] in self?.dismissPreview() },
            edit: { [weak self] in self?.edit(image, on: screen) },
            save: { [weak self] in
                guard let self else { return }
                do {
                    _ = try ScreenshotFiles.saveToDesktop(image, created: created)
                    self.dismissPreview()
                } catch { self.showNotice(error.localizedDescription, on: screen) }
            }
        )
        preview = present(content, size: CGSize(width: 292, height: 220), on: screen)
        previewExpiry = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.dismissPreview()
        }
    }

    private func showNotice(_ message: String, on screen: NSScreen, showSettings: Bool = false) {
        dismissNotice()
        let openSettings: (() -> Void)? = showSettings ? { [weak self] in
            self?.dismissNotice()
            self?.openScreenRecordingSettings()
        } : nil
        let content = ScreenshotNotice(message: message, dismiss: { [weak self] in self?.dismissNotice() },
                                       openSettings: openSettings)
        notice = present(content, size: CGSize(width: 335, height: 125), on: screen)
    }

    private func present<Content: View>(_ content: Content, size: CGSize, on screen: NSScreen) -> NSPanel {
        let visible = screen.visibleFrame
        let frame = NSRect(x: visible.maxX - size.width - 18, y: visible.minY + 18,
                           width: size.width, height: size.height)
        let panel = ScreenshotPreviewPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                           backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentView = ScreenshotPreviewHostingView(rootView: content)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        return panel
    }

    private func dismissPreview() {
        previewExpiry?.cancel()
        previewExpiry = nil
        preview?.orderOut(nil)
        preview = nil
    }

    private func dismissNotice() {
        notice?.orderOut(nil)
        notice = nil
    }

    private func edit(_ image: CGImage, on screen: NSScreen) {
        dismissPreview()
        let id = UUID()
        let editor = ScreenshotEditorWindow(image: image, on: screen) { [weak self] in self?.editors.removeValue(forKey: id) }
        editors[id] = editor
        NSApp.activate(ignoringOtherApps: true)
        editor.showWindow(nil)
        editor.window?.makeKeyAndOrderFront(nil)
    }

}

private final class ScreenshotPreviewPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class ScreenshotPreviewHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
