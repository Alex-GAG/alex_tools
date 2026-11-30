import AppKit
import Carbon.HIToolbox
import ImageIO
import SwiftUI

@main
struct ScreenshotTests {
    @MainActor
    static func main() throws {
        try checkScreenRecordingPermission()
        try checkSystemShortcutConflicts()
        try checkAdditionalRegionShortcut()
        let source = try sampleImage(width: 128, height: 96)
        let mask = ScreenshotMark(tool: .redact, points: [CGPoint(x: 12.4, y: 7.2), CGPoint(x: 31.3, y: 33.7)],
                                  color: .white.withAlphaComponent(0.1), width: 1, size: 10)
        let blur = ScreenshotMark(tool: .blur, points: [CGPoint(x: 5, y: 5), CGPoint(x: 48, y: 48)],
                                  color: .clear, width: 1, size: 10)
        let flat = try ScreenshotRenderer.render(source, marks: [mask, blur], blur: source)
        let black: [UInt8] = [0, 0, 0, 255]
        for y in 7..<34 {
            for x in 12..<32 { try expect(try pixel(flat, x, y) == black) }
        }
        try expect(try pixel(flat, 3, 3) == [255, 0, 0, 255])
        try expect(try pixel(flat, 3, 90) == [0, 0, 255, 255])
        let png = try ScreenshotFiles.png(flat)
        let decoded = try require(CGImageSourceCreateWithData(png as CFData, nil))
        let restored = try require(CGImageSourceCreateImageAtIndex(decoded, 0, nil))
        try expect(try pixel(restored, 15, 9) == black)
        try expect(try pixel(restored, 3, 90) == [0, 0, 255, 255])

        let crop = try require(ScreenshotFiles.crop(source, selection: CGRect(x: 4, y: 27, width: 8, height: 7),
                                                   displaySize: CGSize(width: 64, height: 48)))
        try expect(crop.width == 16 && crop.height == 14)
        try expect(try pixel(crop, 3, 3) == [0, 0, 255, 255])

        let model = ScreenshotEditorModel(source: source)
        let first = CGPoint(x: 25, y: 25)
        let second = CGPoint(x: 75, y: 25)
        model.selectTool(.number)
        model.begin(at: first, clicks: 1, tolerance: 2)
        model.begin(at: second, clicks: 1, tolerance: 2)
        try expect(model.visibleMarks.map(\.text) == ["1", "2"])
        model.selectTool(.select)
        let moved = CGPoint(x: 45, y: 30)
        model.begin(at: first, clicks: 1, tolerance: 2)
        model.drag(to: moved, from: first)
        model.finishDrag()
        try expect(model.visibleMarks.first?.origin == moved)
        model.undo()
        try expect(model.visibleMarks.first?.origin == first)
        model.redo()
        try expect(model.visibleMarks.first?.origin == moved)
        model.begin(at: second, clicks: 1, tolerance: 2)
        model.deleteSelected()
        try expect(model.nextNumber == 3 && model.visibleMarks.count == 1)
        model.selectTool(.text)
        model.begin(at: CGPoint(x: 10, y: 68), clicks: 1, tolerance: 2)
        let text = try require(model.textInput)
        model.submitText("Заметка", for: text)
        try expect(model.visibleMarks.last?.text == "Заметка")
        let annotated = try model.makeImage()
        var colored = 0
        for y in 66..<92 {
            for x in 8..<52 {
                if try pixel(annotated, x, y) != [0, 0, 255, 255] { colored += 1 }
            }
        }
        try expect(colored > 20)
        model.selectTool(.crop)
        let corner = CGPoint(x: 5, y: 55)
        model.begin(at: corner, clicks: 1, tolerance: 2)
        model.drag(to: CGPoint(x: 60, y: 90), from: corner)
        model.finishDrag()
        let framed = try model.makeImage()
        try expect(framed.width == 55 && framed.height == 35)
        try expect(try pixel(framed, 0, 0) == [0, 0, 255, 255])
        model.undo()
        try expect(model.viewport.width == 128 && model.viewport.height == 96)
        model.addNumber()
        model.addNumber()
        try expect(model.visibleMarks.suffix(2).map(\.text) == ["3", "4"])
        print("PASS screenshot and editor crops, opaque mask after blur, PNG export, numbering, moving, undo, and text rendering")

        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let screen = try require(NSScreen.main)
        var closed = false
        let editor = ScreenshotEditorWindow(image: source, on: screen) { closed = true }
        let window = try require(editor.window)
        let hosting = try require(window.contentViewController as? NSHostingController<ScreenshotEditorView>)
        hosting.view.layoutSubtreeIfNeeded()
        let visible = screen.visibleFrame.insetBy(dx: 22, dy: 22)
        try expect(!window.isMiniaturized)
        try expect(window.frame.width == min(1060, visible.width))
        try expect(window.frame.maxY <= screen.visibleFrame.maxY && window.frame.minY >= screen.visibleFrame.minY)
        try expect(hosting.view.bounds.height >= min(475, visible.height - 40))
        hosting.rootView.model.showsPalette = true
        window.close()
        try expect(closed && !hosting.rootView.model.showsPalette)
        print("PASS initial editor window fits the display and closes with its palette")
    }

    private static func checkScreenRecordingPermission() throws {
        var status = ScreenRecordingPermission.unconfirmed
        status.refresh(preflightGranted: false)
        try expect(status == .unconfirmed)
        status.refresh(preflightGranted: true)
        try expect(status == .granted)
        status.recordCaptureDenied(preflightGranted: true)
        status.refresh(preflightGranted: true)
        try expect(status == .captureDenied)
        status.refresh(preflightGranted: false)
        try expect(status == .unconfirmed)
        status.refresh(preflightGranted: true)
        try expect(status == .granted)
        status.recordCaptureDenied(preflightGranted: false)
        try expect(status == .unconfirmed)
        print("PASS screen permission grant, revocation, capture denial and recovery")
    }

    private static func checkSystemShortcutConflicts() throws {
        let region = ScreenshotMode.region.systemShortcut
        let commandFour = ScreenshotShortcut(keyCode: region.keyCode, modifiers: UInt32(cmdKey), keyLabel: "4")
        let clipboardRegion = ScreenshotShortcut(keyCode: region.keyCode,
                                                  modifiers: region.modifiers | UInt32(controlKey), keyLabel: "4")
        let key = "kHISymbolicHotKeyCode"
        let modifiers = "kHISymbolicHotKeyModifiers"
        let enabled = "kHISymbolicHotKeyEnabled"
        let alwaysEnabled: [[String: NSNumber]] = [
            [key: NSNumber(value: clipboardRegion.keyCode), modifiers: NSNumber(value: clipboardRegion.modifiers),
             enabled: true],
            [key: NSNumber(value: region.keyCode), enabled: true]
        ]
        for isEnabled in [true, false] {
            let regionBinding = [key: NSNumber(value: region.keyCode), modifiers: NSNumber(value: region.modifiers),
                                 enabled: NSNumber(value: isEnabled)]
            let system = ScreenshotHotKeys.SystemBinding.enabled(in: alwaysEnabled + [regionBinding])
            try expect(system.count == (isEnabled ? 2 : 1))
            try expect(system.contains { $0.matches(region) } == isEnabled)
            try expect(system.contains { $0.matches(clipboardRegion) })
            try expect(!system.contains { $0.matches(commandFour) })
            try expect(!system.contains { $0.matches(ScreenshotMode.region.defaultShortcut) })
        }
        print("PASS screenshot shortcut conflicts match exact enabled macOS bindings")
    }

    @MainActor
    private static func checkAdditionalRegionShortcut() throws {
        let suite = "com.alextools.tests.shortcuts.\(UUID().uuidString)"
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let modifiers = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        let primary = ScreenshotShortcut(keyCode: UInt32(kVK_F18), modifiers: modifiers, keyLabel: "F18")
        let additional = ScreenshotShortcut(keyCode: UInt32(kVK_F19), modifiers: modifiers, keyLabel: "F19")
        defaults.set(try JSONEncoder().encode(primary), forKey: "screenshots.hotkey.2")
        try expect(ScreenshotShortcutSlot.region.load(from: defaults) == primary)
        try expect(ScreenshotShortcutSlot.additionalRegion.load(from: defaults) == nil)
        ScreenshotShortcutSlot.additionalRegion.save(additional, to: defaults)
        try expect(ScreenshotShortcutSlot.additionalRegion.load(from: defaults) == additional)
        try expect(ScreenshotShortcutSlot.region.load(from: defaults) == primary)

        _ = NSApplication.shared
        let keys = ScreenshotHotKeys()
        try expect(keys.start())
        defer { keys.stop() }
        try expect(ScreenshotShortcutSlot.region.mode == .region)
        try expect(ScreenshotShortcutSlot.additionalRegion.mode == .region)
        try expect(keys.replace(.region, with: primary, previous: nil))
        try expect(keys.replace(.additionalRegion, with: additional, previous: nil))
        try expect(keys.isRegistered(.region) && keys.isRegistered(.additionalRegion))
        keys.unregister(.additionalRegion)
        ScreenshotShortcutSlot.additionalRegion.save(nil, to: defaults)
        try expect(keys.isRegistered(.region) && !keys.isRegistered(.additionalRegion))
        try expect(ScreenshotShortcutSlot.additionalRegion.load(from: defaults) == nil)
        try expect(ScreenshotShortcutSlot.screen.load(from: defaults) == ScreenshotMode.screen.defaultShortcut)
        print("PASS independent area shortcuts, compatibility with saved shortcut, and removal")
    }

    private static func sampleImage(width: Int, height: Int) throws -> CGImage {
        var data = Data()
        for y in 0..<height {
            for _ in 0..<width {
                data.append(contentsOf: y < height / 2 ? [255, 0, 0, 255] : [0, 0, 255, 255])
            }
        }
        let color = CGColorSpace(name: CGColorSpace.sRGB)!
        let provider = try require(CGDataProvider(data: data as CFData))
        return try require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                   bytesPerRow: width * 4, space: color,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    private static func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let crop = try require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var data = [UInt8](repeating: 0, count: 4)
        try data.withUnsafeMutableBytes {
            let buffer = try require(CGContext(data: $0.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                               bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            buffer.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return data
    }

    private struct Failed: Error { let line: UInt }

    private static func require<T>(_ value: T?, line: UInt = #line) throws -> T {
        guard let value else { throw Failed(line: line) }
        return value
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, line: UInt = #line) throws {
        guard try condition() else { throw Failed(line: line) }
    }
}
