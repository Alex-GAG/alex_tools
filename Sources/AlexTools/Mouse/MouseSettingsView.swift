import AppKit
import SwiftUI

struct MouseSettingsView: View {
    @ObservedObject var controller: MouseController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Боковые кнопки").font(.headline)
                    VStack(alignment: .leading, spacing: 12) {
                        Label(controller.status.title, systemImage: statusIcon)
                            .font(.callout)
                            .foregroundStyle(controller.status == .active ? Palette.teal : Color.secondary)
                        if controller.status == .mouseAlexRunning {
                            Text("Выйдите из MouseAlex. AlexTools подхватит назначения автоматически.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else if controller.hasAccessibility, controller.status == .unavailable {
                            Text("Если вы только что выдали доступ, перезапустите AlexTools.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if controller.bindings.isEmpty {
                            Text("Назначений пока нет").foregroundStyle(.secondary)
                        }
                        ForEach(controller.bindings, id: \.button) { binding in
                            Divider()
                            bindingRow(binding)
                        }
                        recordingControls
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .modifier(Surface())
                }
                MousePermissionRow(controller: controller).padding(16).modifier(Surface())
            }
            .padding(27)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { controller.refresh() }
        .onDisappear { controller.cancelRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            controller.cancelRecording()
        }
    }

    private var statusIcon: String {
        switch controller.status {
        case .active: "checkmark.circle.fill"
        case .waitingForBinding: "computermouse"
        default: "exclamationmark.circle"
        }
    }

    private func bindingRow(_ binding: MouseBinding) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Кнопка \(binding.button)").fontWeight(.semibold)
                Text(binding.shortcut.displayName)
                    .font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Изменить") { controller.record(replacing: binding.button) }
                .disabled(!controller.status.canCapture || controller.recording != nil)
                .accessibilityLabel("Изменить назначение кнопки \(binding.button)")
            Button("Удалить") { controller.remove(binding.button) }
                .disabled(controller.recording != nil)
                .accessibilityLabel("Удалить назначение кнопки \(binding.button)")
        }
    }

    @ViewBuilder
    private var recordingControls: some View {
        if let feedback = controller.feedback {
            Label(feedback, systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.red)
        }
        if let recording = controller.recording {
            switch recording {
            case .mouse:
                Text("Нажмите нужную боковую кнопку мыши.")
            case .keyboard(_, let button):
                Picker("Кнопка \(button)", selection: $controller.singleKeyOnly) {
                    Text("Одна клавиша").tag(true)
                    Text("Сочетание").tag(false)
                }
                .pickerStyle(.segmented)
                Text(controller.singleKeyOnly
                     ? "Нажмите одну клавишу, например букву, пробел, Esc или Shift."
                     : "Нажмите клавишу или сочетание. Esc отменяет запись.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Отмена") { controller.cancelRecording() }
        } else if controller.bindings.count < MouseBinding.maximumCount {
            Button("Добавить кнопку") { controller.record() }
                .disabled(!controller.status.canCapture)
        }
    }
}

struct MousePermissionRow: View {
    @ObservedObject var controller: MouseController

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "computermouse")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.violet)
                .frame(width: 34, height: 34)
                .background(Palette.violet.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Универсальный доступ").fontWeight(.semibold)
                if controller.hasAccessibility {
                    Label("Разрешение выдано", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Palette.teal)
                } else {
                    Text("Нужен, чтобы боковые кнопки мыши могли нажимать клавиши и сочетания.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Запросить доступ") { controller.requestAccessibility() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
