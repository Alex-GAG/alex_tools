import AppKit
import ApplicationServices

struct StatusIcon: Identifiable, Equatable {
    let id: String
    let bundleID: String?
    let name: String
    let label: String
    let signature: String
    let x: CGFloat?
    let isSystem: Bool
}

struct StatusProcess {
    let pid: pid_t
    let bundleID: String?
    let name: String
    let isSystem: Bool
    let isMenuBarAgent: Bool
}

enum MenuBarInventory {
    private struct Entry {
        let icon: StatusIcon
        let element: AXUIElement
    }

    @MainActor static func processes() -> [StatusProcess] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard !app.isTerminated, app.processIdentifier > 0 else { return nil }
            let bundleID = app.bundleIdentifier
            return StatusProcess(pid: app.processIdentifier, bundleID: bundleID,
                                 name: app.localizedName ?? bundleID ?? "PID \(app.processIdentifier)",
                                 isSystem: app.bundleURL?.path.hasPrefix("/System/") == true || bundleID?.hasPrefix("com.apple.") == true,
                                 isMenuBarAgent: bundleID == "com.apple.MenuBarAgent" || app.bundleURL?.lastPathComponent == "MenuBarAgent.app")
        }
    }

    static func scan(_ processes: [StatusProcess]) -> [StatusIcon] {
        processes.flatMap(entries).map(\.icon)
    }

    static func press(_ icon: StatusIcon, in processes: [StatusProcess]) -> Bool {
        let candidates = processes.filter { $0.bundleID == icon.bundleID }
        guard let target = candidates.lazy.flatMap(entries).first(where: { $0.icon.id == icon.id }) else { return false }
        let result = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
        // Some menus start tracking before their AX request returns.
        if result == .success || result == .cannotComplete { return true }
        return AXUIElementPerformAction(target.element, kAXShowMenuAction as CFString) == .success
    }

    private static func entries(_ process: StatusProcess) -> [Entry] {
        let app = AXUIElementCreateApplication(process.pid)
        AXUIElementSetMessagingTimeout(app, 0.07)
        if process.isMenuBarAgent { return systemIcons(app, process) }
        guard let bar: AXUIElement = read(app, "AXExtrasMenuBar") else { return [] }
        let children: [AXUIElement] = read(bar, kAXChildrenAttribute) ?? []
        var counts: [String: Int] = [:]
        return children.enumerated().map { number, element in
            let identifier: String = read(element, kAXIdentifierAttribute) ?? ""
            let title: String? = read(element, kAXTitleAttribute)
            let description: String? = read(element, kAXDescriptionAttribute)
            let value: String? = read(element, kAXValueAttribute)
            let help: String? = read(element, kAXHelpAttribute)
            let label = [title, description, help].compactMap { $0 }.first { !$0.isEmpty && $0 != process.name }
            let index = counts[identifier, default: 0]
            counts[identifier] = index + 1
            let id = "\(process.bundleID ?? "pid\(process.pid)")|\(identifier)|\(index)"
            let signature = [title, description, value].compactMap { $0 }.joined(separator: "|")
            let icon = StatusIcon(id: id, bundleID: process.bundleID, name: process.name,
                                  label: label ?? (children.count > 1 ? "Значок \(number + 1)" : ""),
                                  signature: signature, x: position(element)?.x, isSystem: process.isSystem)
            return Entry(icon: icon, element: element)
        }
    }

    private static func systemIcons(_ app: AXUIElement, _ process: StatusProcess) -> [Entry] {
        var seen: Set<String> = []
        return descendants(app, depth: 5).compactMap { element in
            guard let identifier: String = read(element, kAXIdentifierAttribute),
                  identifier.hasPrefix("com.apple.menuextra."), seen.insert(identifier).inserted else { return nil }
            let description: String? = read(element, kAXDescriptionAttribute)
            let title: String? = read(element, kAXTitleAttribute)
            let label = [title, description].compactMap { $0 }.first { !$0.isEmpty }
                ?? identifier.replacingOccurrences(of: "com.apple.menuextra.", with: "")
            let icon = StatusIcon(id: identifier, bundleID: process.bundleID, name: "macOS", label: label,
                                  signature: label, x: position(element)?.x, isSystem: true)
            return Entry(icon: icon, element: element)
        }
    }

    private static func descendants(_ root: AXUIElement, depth: Int) -> [AXUIElement] {
        guard depth > 0 else { return [] }
        let children: [AXUIElement] = read(root, kAXChildrenAttribute) ?? []
        let windows: [AXUIElement] = depth == 5 ? read(root, kAXWindowsAttribute) ?? [] : []
        return (children + windows).flatMap { [$0] + descendants($0, depth: depth - 1) }
    }

    private static func position(_ element: AXUIElement) -> CGPoint? {
        guard let value: AXValue = read(element, kAXPositionAttribute), AXValueGetType(value) == .cgPoint else { return nil }
        var result = CGPoint.zero
        return AXValueGetValue(value, .cgPoint, &result) ? result : nil
    }

    private static func read<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result as? T
    }
}
