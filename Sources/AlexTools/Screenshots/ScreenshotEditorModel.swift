import AppKit
import SwiftUI

@MainActor
final class ScreenshotEditorModel: ObservableObject {
    private struct State {
        var marks: [ScreenshotMark] = []
        var nextNumber = 1
        var crop: CGRect?
    }

    struct TextInput: Identifiable {
        let id = UUID()
        let mark: ScreenshotMark
        let editing: Bool
    }

    let source: CGImage
    @Published var tool: ScreenshotTool = .select
    @Published var color = Color(red: 0.62, green: 0.19, blue: 0.95)
    @Published var showsPalette = false
    @Published var thickness: CGFloat = 5
    @Published var stamp: ScreenshotStamp = .check
    @Published var textInput: TextInput?
    @Published var feedback: String?
    @Published var exportError: String?
    @Published private(set) var selected: UUID?
    @Published private(set) var draft: ScreenshotMark?
    @Published private(set) var blur: CGImage?
    @Published private var state = State()
    private var undoStack: [State] = []
    private var redoStack: [State] = []
    private var moving: ScreenshotMark?

    init(source: CGImage) { self.source = source }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var nextNumber: Int { state.nextNumber }
    var canDelete: Bool { selected != nil }
    var viewport: CGRect { state.crop ?? CGRect(x: 0, y: 0, width: source.width, height: source.height) }
    private var markScale: CGFloat { max(0.55, CGFloat(min(source.width, source.height)) / 680) }

    var visibleMarks: [ScreenshotMark] {
        guard let draft else { return state.marks }
        if moving != nil { return state.marks.map { $0.id == draft.id ? draft : $0 } }
        return state.marks + [draft]
    }

    func selectTool(_ tool: ScreenshotTool) {
        moving = nil
        draft = nil
        self.tool = tool
        if tool != .select { selected = nil }
        if tool == .blur, blur == nil { blur = ScreenshotRenderer.blurred(source) }
    }

    func addNumber() {
        selectTool(.number)
        let inset = min(22 * markScale, min(viewport.width, viewport.height) / 2)
        let step = max(1, 31 * markScale)
        let columns = max(1, Int((viewport.width - inset * 2) / step) + 1)
        let index = nextNumber - 1
        let point = CGPoint(x: viewport.minX + inset + CGFloat(index % columns) * step,
                            y: viewport.minY + min(viewport.height - inset, inset + CGFloat(index / columns) * step))
        appendNumber(at: point)
    }

    func begin(at point: CGPoint, clicks: Int, tolerance: CGFloat) {
        moving = nil
        draft = nil
        feedback = nil
        let existing = state.marks.reversed().first {
            (tool == .select || (tool == .number && $0.tool == .number)) && $0.hits(point, tolerance: tolerance)
        }
        if tool == .select || existing != nil {
            selected = existing?.id
            if let existing, existing.tool == .text, clicks > 1 {
                textInput = TextInput(mark: existing, editing: true)
            } else {
                moving = existing
            }
            return
        }
        if tool == .number {
            appendNumber(at: point)
            return
        }
        let scale = markScale
        let mark = ScreenshotMark(
            tool: tool, points: [point], color: NSColor(color), width: thickness * scale * (tool == .highlight ? 4 : 1),
            size: (tool == .stamp ? 13 : 17) * scale,
            text: tool == .stamp ? stamp.rawValue : ""
        )
        switch tool {
        case .text:
            textInput = TextInput(mark: mark, editing: false)
        case .stamp:
            editState { $0.marks.append(mark) }
            selected = mark.id
        default:
            draft = mark
        }
    }

    private func appendNumber(at point: CGPoint) {
        let mark = ScreenshotMark(tool: .number, points: [point], color: NSColor(color),
                                  width: thickness * markScale, size: 13 * markScale, text: String(nextNumber))
        editState {
            $0.marks.append(mark)
            $0.nextNumber += 1
        }
        selected = mark.id
    }

    func drag(to point: CGPoint, from start: CGPoint) {
        if let moving {
            draft = moving.moved(by: CGPoint(x: point.x - start.x, y: point.y - start.y))
        } else if var mark = draft {
            if mark.tool == .pen || mark.tool == .highlight { mark.points.append(point) }
            else { mark.points = [mark.origin, point] }
            draft = mark
        }
    }

    func finishDrag() {
        defer { draft = nil; moving = nil }
        guard let draft else { return }
        if let moving {
            if moving.origin != draft.origin, let index = state.marks.firstIndex(where: { $0.id == draft.id }) {
                editState { $0.marks[index] = draft }
            }
        } else {
            let rect = draft.frame
            if draft.tool == .crop {
                let crop = rect.integral.intersection(viewport)
                guard crop.width >= 3, crop.height >= 3, crop != viewport else { return }
                editState { $0.crop = crop }
                selected = nil
                tool = .select
                return
            }
            let isArea = draft.tool.isMask || draft.tool == .rectangle || draft.tool == .filledRectangle || draft.tool == .oval
            if isArea && (rect.width < 2 || rect.height < 2) { return }
            if (draft.tool == .line || draft.tool == .arrow) && draft.points.count < 2 { return }
            editState { $0.marks.append(draft) }
            selected = draft.id
        }
    }

    func submitText(_ text: String, for input: TextInput) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { textInput = nil; return }
        var mark = input.mark
        mark.text = trimmed
        if input.editing {
            if let index = state.marks.firstIndex(where: { $0.id == mark.id }) { editState { $0.marks[index] = mark } }
        } else {
            editState { $0.marks.append(mark) }
        }
        selected = mark.id
        textInput = nil
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(state)
        state = previous
        selected = nil
        feedback = nil
    }

    func redo() {
        guard let following = redoStack.popLast() else { return }
        undoStack.append(state)
        state = following
        selected = nil
        feedback = nil
    }

    func deleteSelected() {
        guard let selected else { return }
        moving = nil
        draft = nil
        editState { $0.marks.removeAll { $0.id == selected } }
        self.selected = nil
    }

    func makeImage() throws -> CGImage {
        let image = try ScreenshotRenderer.render(source, marks: state.marks, blur: blur)
        guard let crop = state.crop else { return image }
        guard let cropped = image.cropping(to: crop) else { throw ScreenshotFailure.encode }
        return cropped
    }

    func copyEdited() {
        do {
            try ScreenshotFiles.copy(makeImage())
            feedback = "Готовый снимок в буфере обмена"
        } catch {
            exportError = error.localizedDescription
        }
    }

    private func editState(_ update: (inout State) -> Void) {
        undoStack.append(state)
        if undoStack.count > 60 { undoStack.removeFirst() }
        redoStack.removeAll()
        update(&state)
        feedback = nil
    }
}
