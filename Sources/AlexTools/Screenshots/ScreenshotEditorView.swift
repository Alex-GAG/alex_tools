import AppKit
import SwiftUI

@MainActor
final class ScreenshotEditorWindow: NSWindowController, NSWindowDelegate {
    private let onClose: () -> Void
    private let model: ScreenshotEditorModel

    init(image: CGImage, on screen: NSScreen, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let model = ScreenshotEditorModel(source: image)
        self.model = model
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        let visible = screen.visibleFrame.insetBy(dx: 22, dy: 22)
        let titleHeight = NSWindow.frameRect(forContentRect: .zero, styleMask: style).height
        let size = CGSize(width: min(1060, visible.width), height: min(715, visible.height - titleHeight))
        let editor = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: style,
                              backing: .buffered, defer: false)
        editor.title = "AlexTools — Редактор снимка"
        editor.isReleasedWhenClosed = false
        let hosting = NSHostingController(rootView: ScreenshotEditorView(model: model))
        hosting.sizingOptions = []
        editor.contentViewController = hosting
        editor.contentMinSize = CGSize(width: min(760, size.width), height: min(475, size.height))
        let frameSize = editor.frameRect(forContentRect: CGRect(origin: .zero, size: size)).size
        editor.setFrame(CGRect(x: visible.midX - frameSize.width / 2, y: visible.midY - frameSize.height / 2,
                               width: frameSize.width, height: frameSize.height), display: false)
        super.init(window: editor)
        editor.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func windowWillClose(_ notification: Notification) {
        model.showsPalette = false
        onClose()
    }
}

struct ScreenshotEditorView: View {
    @ObservedObject var model: ScreenshotEditorModel

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            ScreenshotCanvas(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.canvas)
                .accessibilityLabel("Полотно скриншота")
            Divider()
            footer
        }
        .background(Palette.card)
        .tint(Palette.action)
        .sheet(item: $model.textInput) { input in
            ScreenshotTextSheet(initialText: input.mark.text, editing: input.editing) {
                model.submitText($0, for: input)
            }
        }
        .alert("Скриншоты", isPresented: Binding(
            get: { model.exportError != nil }, set: { if !$0 { model.exportError = nil } }
        )) { Button("ОК") { model.exportError = nil } } message: { Text(model.exportError ?? "") }
    }

    private var toolbar: some View {
        HStack(spacing: 5) {
            Button(action: model.undo) { Image(systemName: "arrow.uturn.backward") }
                .disabled(!model.canUndo).help("Отменить · ⌘Z").accessibilityLabel("Отменить")
            Button(action: model.redo) { Image(systemName: "arrow.uturn.forward") }
                .disabled(!model.canRedo).help("Повторить · ⇧⌘Z").accessibilityLabel("Повторить")

            Divider().frame(height: 23).padding(.horizontal, 5)
            ForEach(ScreenshotTool.allCases, id: \.self) { tool in toolButton(tool) }
            Divider().frame(height: 23).padding(.horizontal, 5)

            Button {
                model.showsPalette.toggle()
            } label: {
                RoundedRectangle(cornerRadius: 6)
                    .fill(model.color)
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line) }
                    .frame(width: 34, height: 19)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Цвет пометки")
            .help("Цвет пометки")
            .popover(isPresented: $model.showsPalette, arrowEdge: .bottom) {
                ScreenshotPalette(color: model.color) { color in
                    model.color = color
                    model.showsPalette = false
                }
            }
            Menu {
                Picker("Толщина", selection: $model.thickness) {
                    Text("Тонкая").tag(CGFloat(2))
                    Text("Обычная").tag(CGFloat(5))
                    Text("Толстая").tag(CGFloat(9))
                    Text("Очень толстая").tag(CGFloat(14))
                }
            } label: {
                Image(systemName: "lineweight")
            }
            .accessibilityLabel("Толщина линии")
            .help("Толщина линии")
            if model.tool == .stamp {
                Menu {
                    Picker("Значок", selection: $model.stamp) {
                        ForEach(ScreenshotStamp.allCases, id: \.self) { stamp in
                            Text("\(stamp.rawValue)  \(stamp.title)").tag(stamp)
                        }
                    }
                } label: {
                    Text(model.stamp.rawValue)
                }
                .accessibilityLabel("Выбрать значок")
            }
            Spacer(minLength: 0)
            Button(action: model.deleteSelected) { Image(systemName: "trash") }
                .disabled(!model.canDelete).help("Удалить пометку · Delete").accessibilityLabel("Удалить пометку")
        }
        .buttonStyle(.borderless)
        .font(.system(size: 14, weight: .medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func toolButton(_ tool: ScreenshotTool) -> some View {
        Button {
            if tool == .number { model.addNumber() }
            else { model.selectTool(tool) }
        } label: {
            Image(systemName: tool.icon)
                .frame(width: 30, height: 31)
                .foregroundStyle(model.tool == tool ? Palette.violet : Color.primary)
                .background(model.tool == tool ? Palette.violet.opacity(0.15) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tool.title)
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(model.tool == tool ? .isSelected : [])
    }

    private var footer: some View {
        HStack(spacing: 15) {
            if let feedback = model.feedback {
                Label(feedback, systemImage: "checkmark.circle.fill").foregroundStyle(Palette.teal)
            } else {
                Text(hint).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.copyEdited() } label: {
                Label("Сохранить в буфер", systemImage: "doc.on.clipboard")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("s", modifiers: .command)
            .controlSize(.large)
        }
        .font(.callout)
        .padding(.horizontal, 22)
        .padding(.vertical, 13)
    }

    private var hint: String {
        switch model.tool {
        case .select: return "Перетащите пометку. Двойной щелчок по тексту открывает правку."
        case .crop: return "Выделите часть снимка, которую хотите сохранить."
        case .text: return "Щёлкните в месте, где нужно написать текст."
        case .number: return "Перетащите номер или щёлкните по снимку, чтобы поставить номер \(model.nextNumber)."
        case .stamp: return "Щёлкните по снимку, чтобы поставить значок."
        case .blur: return "Для паролей, токенов и личных данных используйте «Скрыть данные»."
        case .redact: return "Выделите область. Её пиксели будут заменены сплошной заливкой."
        default: return "Нажмите и потяните мышь, чтобы нарисовать пометку."
        }
    }
}

private struct ScreenshotTextSheet: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @ViewState private var text: String
    let editing: Bool
    let accept: (String) -> Void

    init(initialText: String, editing: Bool, accept: @escaping (String) -> Void) {
        _text = State(initialValue: initialText)
        self.editing = editing
        self.accept = accept
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(editing ? "Изменить текст" : "Добавить текст").font(.title2.bold())
            TextEditor(text: $text)
                .font(.body)
                .frame(height: 94)
                .focused($focused)
                .padding(4)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.line) }
                .accessibilityLabel("Текст пометки")
            HStack {
                Spacer()
                Button("Отмена", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(editing ? "Сохранить" : "Добавить") { accept(text); dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(23)
        .frame(width: 405)
        .task { focused = true }
    }
}

private struct ScreenshotCanvas: NSViewRepresentable {
    @ObservedObject var model: ScreenshotEditorModel

    func makeNSView(context: Context) -> ScreenshotCanvasSurface { ScreenshotCanvasSurface(model: model) }

    func updateNSView(_ view: ScreenshotCanvasSurface, context: Context) { view.needsDisplay = true }
}

private final class ScreenshotCanvasSurface: NSView {
    let model: ScreenshotEditorModel
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private var anchor: CGPoint?

    init(model: ScreenshotEditorModel) {
        self.model = model
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    private var scale: CGFloat {
        max(0.001, min((bounds.width - 44) / model.viewport.width, (bounds.height - 44) / model.viewport.height))
    }

    private var imageFrame: CGRect {
        let size = CGSize(width: model.viewport.width * scale, height: model.viewport.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let frame = imageFrame
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -4), blur: 13, color: NSColor.black.withAlphaComponent(0.20).cgColor)
        context.setFillColor(NSColor.white.cgColor)
        context.fill(frame)
        context.restoreGState()

        context.saveGState()
        context.clip(to: frame)
        context.translateBy(x: frame.minX, y: frame.minY)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -model.viewport.minX, y: -model.viewport.minY)
        context.interpolationQuality = .high
        let marks = model.visibleMarks
        ScreenshotRenderer.draw(model.source, marks: marks, blur: model.blur, in: context)
        if let highlighted = marks.first(where: { $0.id == model.selected }) ?? model.draft {
            let box = highlighted.frame.insetBy(dx: -4 / scale, dy: -4 / scale)
            context.setStrokeColor(NSColor.white.cgColor)
            context.setLineWidth(3 / scale)
            context.stroke(box)
            context.setStrokeColor(NSColor.systemPurple.cgColor)
            context.setLineWidth(1 / scale)
            context.setLineDash(phase: 0, lengths: [4 / scale, 3 / scale])
            context.stroke(box)
        }
        context.restoreGState()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let position = convert(event.locationInWindow, from: nil)
        guard imageFrame.contains(position) else { return }
        let point = pixel(position)
        anchor = point
        model.begin(at: point, clicks: event.clickCount, tolerance: 7 / scale)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor else { return }
        model.drag(to: pixel(convert(event.locationInWindow, from: nil)), from: anchor)
    }

    override func mouseUp(with event: NSEvent) {
        guard anchor != nil else { return }
        anchor = nil
        model.finishDrag()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { model.deleteSelected() }
        else { super.keyDown(with: event) }
    }

    @objc func undo(_ sender: Any?) { model.undo() }
    @objc func redo(_ sender: Any?) { model.redo() }

    private func pixel(_ point: CGPoint) -> CGPoint {
        let view = model.viewport
        return CGPoint(x: view.minX + min(max(0, (point.x - imageFrame.minX) / scale), view.width),
                       y: view.minY + min(max(0, (point.y - imageFrame.minY) / scale), view.height))
    }
}
