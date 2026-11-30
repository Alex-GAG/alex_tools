import AppKit
import Carbon.HIToolbox
import SwiftUI

struct ScreenshotSettingsView: View {
    @ObservedObject var controller: ScreenshotController
    @ViewState private var recording: ScreenshotShortcutSlot?
    @ViewState private var monitor: Any?
    @ViewState private var feedback: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Сочетания клавиш").font(.headline)
                    VStack(spacing: 0) {
                        shortcutRow(.screen)
                        Divider().padding(.horizontal, 16)
                        shortcutRow(.region)
                        additionalRegionShortcut
                    }
                    .modifier(Surface())
                    if let feedback {
                        Label(feedback, systemImage: "exclamationmark.circle")
                            .font(.callout).foregroundStyle(.red)
                    }
                    if let recording {
                        Button("Назначить \(recording.mode.systemShortcut.label)") {
                            feedback = controller.setShortcut(recording.mode.systemShortcut, for: recording)
                            stopRecording()
                        }
                    }
                    Text("Чтобы использовать ⇧⌘3 или ⇧⌘4 в AlexTools, освободите сочетание в macOS: «Клавиатура → Сочетания клавиш → Снимки экрана».")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Настройки клавиатуры…") {
                        stopRecording()
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                ScreenCapturePermissionRow(controller: controller).padding(16).modifier(Surface())
                Text("Снимок сразу попадает в буфер обмена. В карточке можно открыть редактор или сохранить PNG в папку screenshots на рабочем столе.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(27)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            controller.refreshPermission()
            controller.refreshShortcutAvailability()
        }
        .onDisappear { stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            stopRecording()
        }
    }

    private func shortcutRow(_ slot: ScreenshotShortcutSlot) -> some View {
        let mode = slot.mode
        return HStack(spacing: 11) {
            Image(systemName: mode.icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.violet)
                .frame(width: 34, height: 34)
                .background(Palette.violet.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(mode.title).fontWeight(.semibold)
                if let issue = controller.shortcutIssues[slot] {
                    Text(issue.description).font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
            recordButton(slot, label: "Сочетание клавиш: \(mode.title)")
            Button("Снять") { stopRecording(); controller.capture(mode) }
                .disabled(controller.busy)
                .accessibilityLabel("Снять: \(mode.title)")
        }
        .padding(16)
    }

    private var additionalRegionShortcut: some View {
        let slot = ScreenshotShortcutSlot.additionalRegion
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Дополнительное сочетание").font(.callout)
                    .foregroundStyle(.secondary)
                if let issue = controller.shortcutIssues[slot] {
                    Text(issue.description).font(.caption).foregroundStyle(.red)
                }
            }
            Spacer()
            recordButton(slot, label: "Дополнительное сочетание для области экрана")
            if controller.shortcuts[slot] != nil {
                Button {
                    stopRecording()
                    controller.removeAdditionalRegionShortcut()
                    feedback = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .help("Удалить дополнительное сочетание")
                .accessibilityLabel("Удалить дополнительное сочетание для области экрана")
            }
        }
        .padding(.leading, 61)
        .padding(.trailing, 16)
        .padding(.bottom, 16)
    }

    private func recordButton(_ slot: ScreenshotShortcutSlot, label: String) -> some View {
        Button {
            if recording == slot { stopRecording() }
            else { startRecording(slot) }
        } label: {
            Text(recording == slot ? "Нажмите клавиши…" : controller.shortcuts[slot]?.label ?? "Назначить")
                .font(.system(.callout, design: .monospaced))
                .frame(minWidth: 84)
        }
        .accessibilityLabel(label)
        .help("Назначить сочетание. Esc отменяет запись.")
    }

    private func startRecording(_ slot: ScreenshotShortcutSlot) {
        stopRecording()
        feedback = nil
        recording = slot
        controller.beginRecordingShortcut()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
            } else if let shortcut = ScreenshotShortcut(event: event) {
                feedback = controller.setShortcut(shortcut, for: slot)
                if feedback == nil { stopRecording() }
            } else {
                feedback = "Добавьте к клавише хотя бы одну из ⌘, ⌥ или ⌃."
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        controller.endRecordingShortcut()
    }
}

struct ScreenshotNotice: View {
    let message: String
    let dismiss: () -> Void
    let openSettings: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Скриншоты", systemImage: "camera.viewfinder").fontWeight(.semibold)
                Spacer()
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Закрыть уведомление")
            }
            Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let openSettings {
                Button("Системные настройки", action: openSettings)
                    .buttonStyle(.bordered)
            }
        }
        .padding(13)
        .frame(width: 335, height: 125, alignment: .leading)
        .foregroundStyle(.white)
        .background(Color(red: 0.16, green: 0.14, blue: 0.20), in: RoundedRectangle(cornerRadius: 15))
        .environment(\.colorScheme, .dark)
    }
}

struct ScreenCapturePermissionRow: View {
    @ObservedObject var controller: ScreenshotController

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "record.circle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.violet)
                .frame(width: 34, height: 34)
                .background(Palette.violet.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Запись экрана").fontWeight(.semibold)
                if controller.screenPermission == .granted {
                    Label("Разрешение выдано", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Palette.teal)
                } else {
                    Label(controller.screenPermission == .captureDenied
                          ? "macOS отклонила захват экрана"
                          : "Доступ для этой сборки не подтверждён", systemImage: "xmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                    Text("Если AlexTools уже включён в macOS, удалите старую запись, добавьте текущую сборку и перезапустите приложение.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        if controller.screenPermission == .unconfirmed {
                            Button("Запросить доступ") { controller.requestPermission() }
                        }
                        Button("Системные настройки…") { controller.openScreenRecordingSettings() }
                    }
                    Button("Показать текущую сборку в Finder") { controller.revealAppInFinder() }
                        .buttonStyle(.link)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            while !Task.isCancelled {
                controller.refreshPermission()
                do { try await Task.sleep(nanoseconds: 2_000_000_000) }
                catch { return }
            }
        }
    }
}

struct ScreenshotPreview: View {
    let image: CGImage
    let dismiss: () -> Void
    let edit: () -> Void
    let save: () -> Void

    var body: some View {
        VStack(spacing: 11) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.24))
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 24, height: 24)
                        .background(.black.opacity(0.75), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Закрыть предпросмотр")
                .padding(7)
            }
            .frame(height: 153)
            .clipShape(RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 8) {
                Button(action: edit) { Text("Редактировать").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(Palette.action)
                Button(action: save) { Text("Сохранить").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
            .controlSize(.large)
        }
        .padding(13)
        .frame(width: 292, height: 220)
        .foregroundStyle(.white)
        .background(Color(red: 0.16, green: 0.14, blue: 0.20), in: RoundedRectangle(cornerRadius: 16))
        .environment(\.colorScheme, .dark)
    }
}
