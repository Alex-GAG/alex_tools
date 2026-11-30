import ApplicationServices
import Foundation

final class MouseEventTap {
    enum Status: Equatable {
        case needsAccessibility
        case unavailable
        case disabled
        case mouseAlexRunning
        case waitingForBinding
        case active

        var title: String {
            switch self {
            case .needsAccessibility: "Требуется Универсальный доступ"
            case .unavailable: "Перехват недоступен"
            case .disabled: "Перехват выключен"
            case .mouseAlexRunning: "MouseAlex ещё запущен"
            case .waitingForBinding: "Перехват включён · выберите кнопку"
            case .active: "Перехват активен"
            }
        }

        var canCapture: Bool { self == .active || self == .waitingForBinding }
    }

    var bindings: [MouseBinding]
    var onButtonSelection: ((Int64) -> Void)?
    var sendsShortcuts = true

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let keyboardSource: CGEventSource?
    private let post: (CGEvent) -> Void
    private let physicalFlags: () -> CGEventFlags
    private var consumedButtons: Set<Int64> = []
    private var held: [Int64: KeyboardPress] = [:]

    init(bindings: [MouseBinding],
         post: @escaping (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) },
         physicalFlags: @escaping () -> CGEventFlags = { CGEventSource.flagsState(.hidSystemState) }) {
        self.bindings = bindings
        self.post = post
        self.physicalFlags = physicalFlags
        keyboardSource = CGEventSource(stateID: .privateState)
        keyboardSource?.userData = KeyboardPress.sourceTag
        keyboardSource?.localEventsSuppressionInterval = 0
    }

    // The callback, settings and status checks all use the main run loop.
    func refresh(accessibilityGranted: Bool) -> Status {
        guard accessibilityGranted else {
            stop()
            return .needsAccessibility
        }
        guard keyboardSource != nil, CGPreflightPostEventAccess() else {
            stop()
            return .unavailable
        }
        if let tap, !CFMachPortIsValid(tap) { stop() }
        if tap == nil { install() }
        guard let tap else { return .unavailable }
        if !CGEvent.tapIsEnabled(tap: tap) { recover() }
        guard CGEvent.tapIsEnabled(tap: tap) else { return .disabled }
        return bindings.isEmpty ? .waitingForBinding : .active
    }

    func stop() {
        releaseAllShortcuts()
        consumedButtons.removeAll()
        onButtonSelection = nil
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        runLoopSource = nil
        tap = nil
    }

    private func install() {
        let mask = [CGEventType.otherMouseDown, .otherMouseUp, .otherMouseDragged]
            .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let owner = Unmanaged<MouseEventTap>.fromOpaque(context).takeUnretainedValue()
                return owner.handle(type, event: event) ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return
        }
        tap = port
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    // True consumes the original event. The tap sees only auxiliary mouse events.
    func handle(_ type: CGEventType, event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            recover()
            return false
        }
        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        guard button >= 3 else { return false }
        let binding = bindings.first { $0.button == button }

        switch type {
        case .otherMouseDown:
            if consumedButtons.contains(button) { return true }
            if let onButtonSelection {
                self.onButtonSelection = nil
                consumedButtons.insert(button)
                DispatchQueue.main.async { onButtonSelection(button) }
                return true
            }
            guard sendsShortcuts, let binding, let keyboardSource else { return false }
            let physicalFlags = physicalFlags()
            guard let press = binding.shortcut.makePress(source: keyboardSource, physicalFlags: physicalFlags) else { return false }
            consumedButtons.insert(button)
            let events = press.start(physicalFlags: physicalFlags, heldFlags: heldModifierFlags)
            held[button] = press
            events.forEach(post)
            return true
        case .otherMouseUp:
            let wasConsumed = consumedButtons.remove(button) != nil
            releaseShortcut(for: button)
            return wasConsumed
        case .otherMouseDragged:
            return consumedButtons.contains(button)
        default:
            return false
        }
    }

    private func recover() {
        releaseAllShortcuts()
        consumedButtons.removeAll()
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    private var heldModifierFlags: CGEventFlags {
        held.values.reduce(CGEventFlags()) { $0.union($1.modifierFlags) }
    }

    private func releaseAllShortcuts() {
        for button in held.keys.sorted() { releaseShortcut(for: button) }
    }

    private func releaseShortcut(for button: Int64) {
        guard let press = held.removeValue(forKey: button) else { return }
        press.finish(physicalFlags: physicalFlags(), heldFlags: heldModifierFlags).forEach(post)
    }
}
