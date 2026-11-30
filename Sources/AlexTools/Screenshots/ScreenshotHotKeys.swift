import AppKit
import Carbon.HIToolbox

enum ScreenshotMode {
    case screen
    case region

    var title: String { self == .screen ? "Весь экран" : "Область экрана" }
    var icon: String { self == .screen ? "display" : "selection.pin.in.out" }
    var defaultShortcut: ScreenshotShortcut {
        shortcut(modifiers: UInt32(optionKey | shiftKey))
    }

    var systemShortcut: ScreenshotShortcut {
        shortcut(modifiers: UInt32(cmdKey | shiftKey))
    }

    private func shortcut(modifiers: UInt32) -> ScreenshotShortcut {
        ScreenshotShortcut(keyCode: UInt32(self == .screen ? kVK_ANSI_3 : kVK_ANSI_4),
                           modifiers: modifiers, keyLabel: self == .screen ? "3" : "4")
    }
}

enum ScreenshotShortcutSlot: UInt32, CaseIterable {
    case screen = 1
    case region = 2
    case additionalRegion = 3

    var mode: ScreenshotMode { self == .screen ? .screen : .region }

    private var preferenceKey: String { "screenshots.hotkey.\(rawValue)" }

    func load(from defaults: UserDefaults = .standard) -> ScreenshotShortcut? {
        if let data = defaults.data(forKey: preferenceKey),
           let shortcut = try? JSONDecoder().decode(ScreenshotShortcut.self, from: data) {
            return shortcut
        }
        return self == .additionalRegion ? nil : mode.defaultShortcut
    }

    func save(_ shortcut: ScreenshotShortcut?, to defaults: UserDefaults = .standard) {
        if let shortcut {
            if let data = try? JSONEncoder().encode(shortcut) { defaults.set(data, forKey: preferenceKey) }
        } else {
            defaults.removeObject(forKey: preferenceKey)
        }
    }
}

struct ScreenshotShortcut: Codable, Equatable {
    let keyCode: UInt32
    let modifiers: UInt32
    let keyLabel: String

    var label: String {
        let flags = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return flags.compactMap { modifiers & UInt32($0.0) != 0 ? $0.1 : nil }.joined() + keyLabel
    }

    init(keyCode: UInt32, modifiers: UInt32, keyLabel: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.keyLabel = keyLabel
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags
        guard flags.contains(.command) || flags.contains(.option) || flags.contains(.control) else { return nil }
        let modifierPairs: [(NSEvent.ModifierFlags, Int)] = [
            (.command, cmdKey), (.option, optionKey), (.control, controlKey), (.shift, shiftKey)
        ]
        var mask: UInt32 = 0
        for (flag, carbonFlag) in modifierPairs where flags.contains(flag) { mask |= UInt32(carbonFlag) }
        let special: [Int: String] = [
            kVK_Space: "Пробел", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5",
            kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
            kVK_F11: "F11", kVK_F12: "F12"
        ]
        let label = special[Int(event.keyCode)] ?? event.characters(byApplyingModifiers: [])?.uppercased()
        guard let label, !label.isEmpty, label.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }
        self.init(keyCode: UInt32(event.keyCode), modifiers: mask, keyLabel: label)
    }

    func matches(_ other: ScreenshotShortcut) -> Bool {
        keyCode == other.keyCode && modifiers == other.modifiers
    }
}

@MainActor
final class ScreenshotHotKeys {
    struct SystemBinding: Equatable {
        let keyCode: UInt32
        let modifiers: UInt32

        func matches(_ shortcut: ScreenshotShortcut) -> Bool {
            keyCode == shortcut.keyCode && modifiers == shortcut.modifiers
        }

        static func enabled(in values: [[String: NSNumber]]) -> [Self] {
            values.compactMap { entry in
                // Swift can't import the CFSTR macros from CarbonEvents.h.
                guard entry["kHISymbolicHotKeyEnabled"]?.boolValue == true,
                      let keyCode = entry["kHISymbolicHotKeyCode"]?.uint32Value,
                      let modifiers = entry["kHISymbolicHotKeyModifiers"]?.uint32Value else { return nil }
                return Self(keyCode: keyCode, modifiers: modifiers)
            }
        }
    }

    private static let signature: OSType = 0x41545353 // ATSS
    private var events: EventHandlerRef?
    private var registrations: [ScreenshotShortcutSlot: EventHotKeyRef] = [:]
    var onCapture: ((ScreenshotMode) -> Void)?

    static func systemBindings() -> [SystemBinding] {
        var keys: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&keys) == noErr,
              let values = keys?.takeRetainedValue() as? [[String: NSNumber]] else { return [] }
        return SystemBinding.enabled(in: values)
    }

    func isRegistered(_ slot: ScreenshotShortcutSlot) -> Bool { registrations[slot] != nil }

    func start() -> Bool {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotKey = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey) == noErr,
                  hotKey.signature == ScreenshotHotKeys.signature,
                  let slot = ScreenshotShortcutSlot(rawValue: hotKey.id) else { return OSStatus(eventNotHandledErr) }
            let keys = Unmanaged<ScreenshotHotKeys>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { keys.onCapture?(slot.mode) }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &events) == noErr
    }

    func stop() {
        suspend()
        if let events { RemoveEventHandler(events) }
        events = nil
    }

    func suspend() {
        for registration in registrations.values { UnregisterEventHotKey(registration) }
        registrations.removeAll()
    }

    func replace(_ slot: ScreenshotShortcutSlot, with shortcut: ScreenshotShortcut, previous: ScreenshotShortcut?) -> Bool {
        guard events != nil else { return false }
        unregister(slot)
        if register(slot, shortcut: shortcut) { return true }
        if let previous { _ = register(slot, shortcut: previous) }
        return false
    }

    func unregister(_ slot: ScreenshotShortcutSlot) {
        if let current = registrations.removeValue(forKey: slot) { UnregisterEventHotKey(current) }
    }

    private func register(_ slot: ScreenshotShortcutSlot, shortcut: ScreenshotShortcut) -> Bool {
        var reference: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: slot.rawValue)
        guard RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, id, GetApplicationEventTarget(),
                                 UInt32(kEventHotKeyExclusive), &reference) == noErr,
              let reference else { return false }
        registrations[slot] = reference
        return true
    }
}
