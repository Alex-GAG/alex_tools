import AppKit

@main
struct MouseTests {
    static func main() throws {
        let back = MouseBinding(button: 3, shortcut: try shortcut(code: 0, letter: "a"))
        let forward = MouseBinding(button: 4, shortcut: try shortcut(code: 11, letter: "b"))
        let encoder = PropertyListEncoder()
        let settings = try encoder.encode([back, back, forward])
        let decoded = MouseBinding.decode(["mouseBindings": settings])
        try expect(decoded.map(\.button) == [3, 4])
        try expect(decoded.map(\.shortcut.keyName) == [back.shortcut.keyName, forward.shortcut.keyName])
        let legacy = try encoder.encode(forward)
        try expect(MouseBinding.decode(["mouseBinding": legacy]).map(\.button) == [4])
        print("PASS MouseAlex preferences import, legacy format, and duplicate filtering")

        var posted: [CGEvent] = []
        let tap = MouseEventTap(bindings: [back, forward], post: { posted.append($0) }, physicalFlags: { [] })
        try expect(!tap.handle(.otherMouseDown, event: try mouseEvent(2)))
        try expect(!tap.handle(.otherMouseDown, event: try mouseEvent(5)))
        try expect(!tap.handle(.otherMouseUp, event: try mouseEvent(3)))
        try expect(posted.isEmpty)

        try expect(tap.handle(.otherMouseDown, event: try mouseEvent(3)))
        try expect(tap.handle(.otherMouseDown, event: try mouseEvent(3)))
        try expect(tap.handle(.otherMouseDragged, event: try mouseEvent(3)))
        try expect(tap.handle(.otherMouseDown, event: try mouseEvent(4)))
        try expect(posted.map(\.type) == [.flagsChanged, .keyDown, .keyDown])
        try expect(posted[1].getIntegerValueField(.keyboardEventKeycode) == 0)
        try expect(posted[2].getIntegerValueField(.keyboardEventKeycode) == 11)
        try expect(posted.allSatisfy { $0.flags.contains(.maskCommand) })

        try expect(tap.handle(.otherMouseUp, event: try mouseEvent(3)))
        try expect(posted.map(\.type) == [.flagsChanged, .keyDown, .keyDown, .keyUp])
        tap.bindings = [back]
        try expect(tap.handle(.otherMouseUp, event: try mouseEvent(4)))
        try expect(posted.map(\.type).suffix(2) == [.keyUp, .flagsChanged])
        try expect(posted.last?.flags.contains(.maskCommand) == false)

        posted.removeAll()
        tap.sendsShortcuts = false
        try expect(!tap.handle(.otherMouseDown, event: try mouseEvent(3)))
        try expect(!tap.handle(.otherMouseUp, event: try mouseEvent(3)))
        try expect(posted.isEmpty)
        tap.sendsShortcuts = true
        try expect(tap.handle(.otherMouseDown, event: try mouseEvent(3)))
        tap.stop()
        try expect(posted.map(\.type) == [.flagsChanged, .keyDown, .keyUp, .flagsChanged])
        print("PASS mouse filtering, held keys, shared modifiers, reload and shutdown releases")
        try testSingleKeys()
    }

    private static func testSingleKeys() throws {
        let letter = try keyEvent(code: 0, letter: "a", flags: [])
        let shortcut = try KeyboardShortcut.singleKey(from: letter).unwrap()
        try expect(shortcut.displayName == shortcut.keyName && shortcut.modifiers == 0)
        let combination = try keyEvent(code: 0, letter: "a", flags: .command)
        try expect(KeyboardShortcut.singleKey(from: combination) == nil)
        for (code, name) in [(0x31, "Space"), (0x35, "Escape"), (0x7B, "←"), (0x60, "F5")] {
            let event = try keyEvent(code: UInt16(code), letter: "", flags: [])
            try expect(KeyboardShortcut.singleKey(from: event)?.displayName == name)
        }
        guard let shift = CGEvent(keyboardEventSource: nil, virtualKey: 0x38, keyDown: true) else {
            throw TestFailure.expectation(line: #line)
        }
        shift.type = .flagsChanged
        shift.flags = .maskShift
        let modifier = try KeyboardShortcut.singleKey(from: NSEvent(cgEvent: shift).unwrap()).unwrap()
        try expect(modifier.displayName == "Shift")
        shift.flags = []
        try expect(KeyboardShortcut.singleKey(from: NSEvent(cgEvent: shift).unwrap()) == nil)

        let bindings = [MouseBinding(button: 3, shortcut: shortcut), MouseBinding(button: 4, shortcut: modifier)]
        let data = try PropertyListEncoder().encode(bindings)
        let restored = MouseBinding.decode(["mouseBindings": data])
        try expect(restored.map(\.shortcut.displayName) == [shortcut.displayName, "Shift"])
        var posted: [CGEvent] = []
        let tap = MouseEventTap(bindings: restored, post: { posted.append($0) }, physicalFlags: { [] })
        try expect(tap.handle(.otherMouseDown, event: try mouseEvent(3)))
        try expect(tap.handle(.otherMouseDown, event: try mouseEvent(3)))
        try expect(tap.handle(.otherMouseUp, event: try mouseEvent(3)))
        try expect(posted.map(\.type) == [.keyDown, .keyUp])
        try expect(posted.allSatisfy { $0.flags.isEmpty && $0.getIntegerValueField(.keyboardEventKeycode) == 0 })
        posted.removeAll()
        try expect(tap.handle(.otherMouseDown, event: try mouseEvent(4)))
        tap.stop()
        try expect(posted.map(\.type) == [.flagsChanged, .flagsChanged])
        try expect(posted.first?.flags.contains(.maskShift) == true && posted.last?.flags.isEmpty == true)
        print("PASS single keys, modifiers, persistence and release")
    }

    private static func shortcut(code: UInt16, letter: String) throws -> KeyboardShortcut {
        KeyboardShortcut(event: try keyEvent(code: code, letter: letter, flags: .command))
    }

    private static func keyEvent(code: UInt16, letter: String, flags: NSEvent.ModifierFlags) throws -> NSEvent {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                          timestamp: 0, windowNumber: 0, context: nil,
                                          characters: letter, charactersIgnoringModifiers: letter,
                                          isARepeat: false, keyCode: code) else {
            throw TestFailure.expectation(line: #line)
        }
        return event
    }

    private static func mouseEvent(_ button: Int64) throws -> CGEvent {
        guard let event = CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown,
                                  mouseCursorPosition: .zero, mouseButton: .center) else {
            throw TestFailure.expectation(line: #line)
        }
        event.setIntegerValueField(.mouseEventButtonNumber, value: button)
        return event
    }

    private static func expect(_ condition: @autoclosure () throws -> Bool, line: UInt = #line) throws {
        guard try condition() else {
            throw TestFailure.expectation(line: line)
        }
    }

    fileprivate enum TestFailure: Error { case expectation(line: UInt) }
}

private extension Optional {
    func unwrap(line: UInt = #line) throws -> Wrapped {
        guard let self else { throw MouseTests.TestFailure.expectation(line: line) }
        return self
    }
}
