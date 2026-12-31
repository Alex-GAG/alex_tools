import AppKit
import ApplicationServices

@MainActor
final class MouseController: ObservableObject {
    enum Recording {
        case mouse(replacing: Int64?, session: UUID)
        case keyboard(replacing: Int64?, button: Int64)
    }

    @Published private(set) var bindings: [MouseBinding]
    @Published private(set) var status: MouseEventTap.Status = .unavailable
    @Published private(set) var hasAccessibility = false
    @Published private(set) var recording: Recording?
    @Published private(set) var feedback: String?
    @Published var singleKeyOnly = false {
        didSet { feedback = nil }
    }

    var onRecordingChanged: ((Bool) -> Void)?

    private let tap: MouseEventTap
    private var keyMonitor: Any?

    init() {
        let bindings = MouseBinding.loadAll()
        self.bindings = bindings
        tap = MouseEventTap(bindings: bindings)
    }

    func refresh() {
        let trusted = AXIsProcessTrusted()
        if trusted != hasAccessibility { hasAccessibility = trusted }
        let isMouseAlexRunning = !NSRunningApplication.runningApplications(
            withBundleIdentifier: MouseBinding.mouseAlexDomain
        ).isEmpty || !NSRunningApplication.runningApplications(
            withBundleIdentifier: MouseBinding.mouseAlexDomain + ".debug"
        ).isEmpty
        let next: MouseEventTap.Status
        if isMouseAlexRunning {
            tap.stop()
            next = .mouseAlexRunning
        } else {
            next = tap.refresh(accessibilityGranted: trusted)
        }
        if next != status { status = next }
        if !next.canCapture { cancelRecording() }
    }

    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        refresh()
        if !hasAccessibility,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func record(replacing button: Int64? = nil) {
        refresh()
        guard status.canCapture, recording == nil,
              button != nil || bindings.count < MouseBinding.maximumCount else { return }
        let session = UUID()
        feedback = nil
        recording = .mouse(replacing: button, session: session)
        tap.sendsShortcuts = false
        awaitButton(session: session)
        onRecordingChanged?(true)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            return self.recordKey(event)
        }
    }

    func remove(_ button: Int64) {
        guard recording == nil else { return }
        save(bindings.filter { $0.button != button })
    }

    func cancelRecording() {
        guard recording != nil else { return }
        tap.onButtonSelection = nil
        tap.sendsShortcuts = true
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        recording = nil
        feedback = nil
        onRecordingChanged?(false)
    }

    func stop() {
        cancelRecording()
        tap.stop()
    }

    private func awaitButton(session: UUID) {
        tap.onButtonSelection = { [weak self] button in
            guard let self, case .mouse(let replacing, let currentSession) = self.recording,
                  currentSession == session else { return }
            if self.bindings.contains(where: { $0.button == button && $0.button != replacing }) {
                self.feedback = "Кнопка \(button) уже назначена. Нажмите другую боковую кнопку."
                self.awaitButton(session: session)
                return
            }
            self.feedback = nil
            self.singleKeyOnly = self.bindings.first { $0.button == replacing }?.shortcut.modifiers == 0
            self.recording = .keyboard(replacing: replacing, button: button)
        }
    }

    private func recordKey(_ event: NSEvent) -> NSEvent? {
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == KeyboardPress.sourceTag { return nil }
        if event.type == .keyDown && event.keyCode == 0x35 && !singleKeyOnly &&
            event.modifierFlags.intersection([.control, .option, .shift, .command]).isEmpty {
            cancelRecording()
            return nil
        }
        guard case .keyboard(let replacing, let button) = recording else { return event }
        if event.type == .keyDown && event.isARepeat { return nil }
        let shortcut: KeyboardShortcut
        if singleKeyOnly {
            guard let key = KeyboardShortcut.singleKey(from: event) else {
                if event.type == .keyDown { feedback = "Нажмите одну клавишу или выберите «Сочетание»." }
                return event.type == .flagsChanged ? event : nil
            }
            shortcut = key
        } else {
            guard event.type == .keyDown else { return event }
            shortcut = KeyboardShortcut(event: event)
        }
        let binding = MouseBinding(button: button, shortcut: shortcut)
        var updated = bindings
        if let index = updated.firstIndex(where: { $0.button == replacing }) {
            updated[index] = binding
        } else {
            updated.append(binding)
        }
        save(updated)
        return event.type == .flagsChanged ? event : nil
    }

    private func save(_ updated: [MouseBinding]) {
        do {
            try MouseBinding.saveAll(updated)
            bindings = updated
            tap.bindings = updated
            cancelRecording()
            feedback = nil
            refresh()
        } catch {
            feedback = "Не удалось сохранить назначение. Попробуйте ещё раз."
        }
    }
}
