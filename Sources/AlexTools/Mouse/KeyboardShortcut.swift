import AppKit
import CoreGraphics

struct MouseBinding: Codable {
    let button: Int64
    let shortcut: KeyboardShortcut

    static let maximumCount = 2
    static let mouseAlexDomain = "local.mousealex.MouseAlex"
    private static let defaultsKey = "mouseBindings"
    private static let legacyDefaultsKey = "mouseBinding"

    static func loadAll(from defaults: UserDefaults = .standard) -> [Self] {
        var current: [String: Any] = [:]
        current[defaultsKey] = defaults.object(forKey: defaultsKey)
        current[legacyDefaultsKey] = defaults.object(forKey: legacyDefaultsKey)
        if !current.isEmpty {
            return decode(current)
        }
        let previous = defaults.persistentDomain(forName: mouseAlexDomain) ?? [:]
        let imported = decode(previous)
        if !imported.isEmpty { try? saveAll(imported, to: defaults) }
        return imported
    }

    static func decode(_ preferences: [String: Any]) -> [Self] {
        let decoder = PropertyListDecoder()
        if let data = preferences[defaultsKey] as? Data,
           let bindings = try? decoder.decode([Self].self, from: data) {
            var seen: Set<Int64> = []
            let valid = bindings.filter { $0.button >= 3 && seen.insert($0.button).inserted }
            return Array(valid.prefix(maximumCount))
        }
        guard let data = preferences[legacyDefaultsKey] as? Data,
              let binding = try? decoder.decode(Self.self, from: data),
              binding.button >= 3 else { return [] }
        return [binding]
    }

    static func saveAll(_ bindings: [Self], to defaults: UserDefaults = .standard) throws {
        defaults.set(try PropertyListEncoder().encode(bindings), forKey: defaultsKey)
    }
}

struct KeyboardShortcut: Codable {
    let keyCode: CGKeyCode
    let modifiers: UInt64
    let keyName: String

    private struct Modifier {
        let name: String
        let flag: CGEventFlags
        let keyCode: CGKeyCode
        let deviceFlag: CGEventFlags

        var flags: CGEventFlags { flag.union(deviceFlag) }
    }

    // macOS virtual key codes and device-dependent flags for the left modifiers.
    private static let supportedModifiers: [Modifier] = [
        Modifier(name: "Control", flag: .maskControl, keyCode: 0x3B, deviceFlag: CGEventFlags(rawValue: 0x01)),
        Modifier(name: "Option", flag: .maskAlternate, keyCode: 0x3A, deviceFlag: CGEventFlags(rawValue: 0x20)),
        Modifier(name: "Shift", flag: .maskShift, keyCode: 0x38, deviceFlag: CGEventFlags(rawValue: 0x02)),
        Modifier(name: "Command", flag: .maskCommand, keyCode: 0x37, deviceFlag: CGEventFlags(rawValue: 0x08)),
    ]
    private static let rightModifiers: [Modifier] = [
        Modifier(name: "Правый Control", flag: .maskControl, keyCode: 0x3E, deviceFlag: CGEventFlags(rawValue: 0x2000)),
        Modifier(name: "Правый Option", flag: .maskAlternate, keyCode: 0x3D, deviceFlag: CGEventFlags(rawValue: 0x40)),
        Modifier(name: "Правый Shift", flag: .maskShift, keyCode: 0x3C, deviceFlag: CGEventFlags(rawValue: 0x04)),
        Modifier(name: "Правый Command", flag: .maskCommand, keyCode: 0x36, deviceFlag: CGEventFlags(rawValue: 0x10)),
    ]
    private static let modifierMask: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
    private static let specialKeys: [CGKeyCode: String] = [
        0x24: "Return", 0x30: "Tab", 0x31: "Space", 0x33: "Delete", 0x35: "Escape",
        0x4C: "Enter", 0x73: "Home", 0x74: "Page Up", 0x75: "Forward Delete",
        0x77: "End", 0x79: "Page Down", 0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6",
        0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
        0x69: "F13", 0x6B: "F14", 0x71: "F15", 0x6A: "F16", 0x40: "F17", 0x4F: "F18",
        0x50: "F19", 0x5A: "F20",
    ]

    private static func modifier(for code: CGKeyCode) -> Modifier? {
        supportedModifiers.first { $0.keyCode == code } ?? rightModifiers.first { $0.keyCode == code }
    }

    init(event: NSEvent) {
        keyCode = event.keyCode
        if event.type == .flagsChanged, let modifier = Self.modifier(for: keyCode) {
            modifiers = 0
            keyName = modifier.name
            return
        }
        modifiers = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            .intersection(Self.modifierMask).rawValue
        let characters = event.characters(byApplyingModifiers: []) ?? ""
        keyName = Self.specialKeys[event.keyCode]
            ?? (characters.isEmpty ? "Клавиша \(event.keyCode)" : characters.uppercased())
    }

    static func singleKey(from event: NSEvent) -> Self? {
        let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)).intersection(modifierMask)
        if event.type == .flagsChanged {
            guard let modifier = modifier(for: event.keyCode), flags == modifier.flag else { return nil }
        } else if !flags.isEmpty {
            return nil
        }
        return Self(event: event)
    }

    var displayName: String {
        (activeModifiers.map(\.name) + [keyName]).joined(separator: " + ")
    }

    private var activeModifiers: [Modifier] {
        Self.supportedModifiers.filter { CGEventFlags(rawValue: modifiers).contains($0.flag) }
    }

    func makePress(source: CGEventSource, physicalFlags: CGEventFlags) -> KeyboardPress? {
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else { return nil }

        if modifiers == 0, let modifier = Self.modifier(for: keyCode) {
            keyDown.type = .flagsChanged
            keyUp.type = .flagsChanged
            return KeyboardPress(keyDown: keyDown, keyUp: keyUp, modifiers: [], standaloneFlags: modifier.flags)
        }

        var startedModifiers: [KeyboardPress.ModifierEvents] = []
        var shortcutFlags = CGEventFlags(rawValue: modifiers)

        for modifier in activeModifiers where !physicalFlags.contains(modifier.flag) {
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: modifier.keyCode, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: modifier.keyCode, keyDown: false) else { return nil }
            shortcutFlags.formUnion(modifier.deviceFlag)
            down.type = .flagsChanged
            up.type = .flagsChanged
            startedModifiers.append(.init(flags: modifier.flags, down: down, up: up))
        }
        keyDown.flags = shortcutFlags
        keyDown.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
        keyUp.flags = shortcutFlags
        return KeyboardPress(keyDown: keyDown, keyUp: keyUp, modifiers: startedModifiers, standaloneFlags: [])
    }
}

struct KeyboardPress {
    static let sourceTag: Int64 = 0x416C6578544D6F75

    struct ModifierEvents {
        let flags: CGEventFlags
        let down: CGEvent
        let up: CGEvent
    }

    let keyDown: CGEvent
    let keyUp: CGEvent
    let modifiers: [ModifierEvents]
    let standaloneFlags: CGEventFlags

    var modifierFlags: CGEventFlags {
        modifiers.reduce(standaloneFlags) { $0.union($1.flags) }
    }

    func start(physicalFlags: CGEventFlags, heldFlags: CGEventFlags) -> [CGEvent] {
        var flags = physicalFlags.union(heldFlags)
        if !standaloneFlags.isEmpty {
            keyDown.flags = flags.union(standaloneFlags)
            return [keyDown]
        }
        let toPress = modifiers.filter { !heldFlags.contains($0.flags) }
        return toPress.map { modifier in
            flags.formUnion(modifier.flags)
            modifier.down.flags = flags
            return modifier.down
        } + [keyDown]
    }

    func finish(physicalFlags: CGEventFlags, heldFlags: CGEventFlags) -> [CGEvent] {
        if !standaloneFlags.isEmpty {
            keyUp.flags = physicalFlags.union(heldFlags)
            return [keyUp]
        }
        var flags = modifierFlags.union(heldFlags)
        let toRelease = modifiers.reversed().filter { !heldFlags.contains($0.flags) }
        return [keyUp] + toRelease.map { modifier in
            flags.subtract(modifier.flags)
            modifier.up.flags = flags.union(physicalFlags)
            return modifier.up
        }
    }
}
