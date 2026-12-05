import AppKit
import RelayCore
import SwiftUI

enum SettingsPage: String, CaseIterable {
    case general = "Основные"
    case network = "Сетевые инструменты"
    case ssh = "SSH-туннели"
    case screenshots = "Скриншоты"
    case mouse = "Мышь"
    case menuBar = "Строка меню"

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .network: return "globe"
        case .ssh: return "terminal"
        case .screenshots: return "camera.viewfinder"
        case .mouse: return "computermouse"
        case .menuBar: return "menubar.rectangle"
        }
    }
}

@MainActor
final class SettingsNavigation: ObservableObject {
    @Published var page: SettingsPage = .general
}

struct Surface: ViewModifier {
    var radius: CGFloat = 16

    func body(content: Content) -> some View {
        content
            .background(Palette.card, in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius).strokeBorder(Palette.line, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

private struct ProxyEditor: Identifiable {
    let id = UUID()
    var profile: ProxyProfile?
}

struct SettingsView: View {
    @ObservedObject var store: ProxyStore
    @ObservedObject var localNetwork: LocalNetworkAccess
    @ObservedObject var screenshots: ScreenshotController
    @ObservedObject var mouse: MouseController
    @ObservedObject var menuBar: MenuBarController
    @ObservedObject var tunnels: SSHTunnelController
    @ObservedObject var navigation: SettingsNavigation
    @AppStorage("showInMenuBar") private var showInMenuBar = true
    @ViewState private var editor: ProxyEditor?

    private var page: SettingsPage { navigation.page }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(Palette.line).frame(width: 1)
            VStack(spacing: 0) {
                header
                Divider()
                Group {
                    switch page {
                    case .general: general
                    case .network: network
                    case .ssh: SSHTunnelSettingsView(controller: tunnels)
                    case .screenshots: ScreenshotSettingsView(controller: screenshots)
                    case .mouse: MouseSettingsView(controller: mouse)
                    case .menuBar: MenuBarSettingsView(controller: menuBar, mouse: mouse)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.top, 37)
            .background(Palette.canvas)
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 800, minHeight: 500)
        .tint(Palette.action)
        .environment(\.locale, Locale(identifier: "ru_RU"))
        .onChange(of: showInMenuBar) { value in
            (NSApp.delegate as? AppDelegate)?.setMenuBarVisibility(value)
        }
        .onChange(of: localNetwork.status) { status in
            if status != .granted, page == .network { navigation.page = .general }
        }
        .sheet(item: $editor) { item in
            ProxyEditorView(existing: item.profile, hasCredentials: item.profile.map(store.hasCredentials) ?? false,
                            suggestedPort: store.suggestPort(), localNetwork: localNetwork) { line, port in
                _ = try store.save(existing: item.profile, line: line, port: port)
            }
        }
        .alert("AlexTools", isPresented: Binding(
            get: { store.message != nil },
            set: { if !$0 { store.message = nil } }
        )) {
            Button("ОК") { store.message = nil }
        } message: {
            Text(store.message ?? "")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 9) {
                if let icon = AppArtwork.brand {
                    Image(nsImage: icon).resizable().frame(width: 31, height: 31)
                }
                Text("AlexTools").font(.system(size: 19, weight: .bold))
            }
            .padding(.horizontal, 9)
            VStack(spacing: 5) {
                ForEach(SettingsPage.allCases, id: \.self) { item in
                    Button {
                        navigation.page = item
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: item.icon).font(.system(size: 15, weight: .medium))
                                .frame(width: 21)
                                .foregroundStyle(page == item ? Palette.violet : Color.secondary)
                            Text(item.rawValue)
                                .font(.system(size: 13, weight: page == item ? .semibold : .regular))
                                .lineLimit(1)
                                .minimumScaleFactor(0.9)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 9)
                        .frame(height: 37)
                        .background(page == item ? Palette.violet.opacity(0.14) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(item == .network && localNetwork.status != .granted)
                    .accessibilityAddTraits(page == item ? .isSelected : [])
                }
            }
            Spacer()
        }
        .padding(.horizontal, 13)
        .padding(.top, 45)
        .frame(width: 226)
        .frame(maxHeight: .infinity)
        .background(Palette.sidebar)
    }

    private var header: some View {
        HStack {
            Text(page == .network ? "SOCKS5" : page.rawValue)
                .font(.system(size: 30, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if page == .network { addButton }
        }
        .padding(.horizontal, 27)
        .padding(.bottom, 17)
    }

    private var addButton: some View {
        Button { editor = ProxyEditor() } label: {
            Label("Добавить", systemImage: "plus")
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 14)
                .frame(minHeight: 34)
                .foregroundStyle(.white)
                .background(Palette.action, in: RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .help("Добавить внешний SOCKS5-прокси")
    }

    private var general: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 9) {
                    sectionTitle("Интерфейс")
                    HStack(spacing: 13) {
                        tileIcon("menubar.rectangle")
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Показывать значок AlexTools").fontWeight(.semibold)
                            Text("При скрытии значка настройки можно открыть из Dock.")
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        Toggle("Показывать значок AlexTools", isOn: $showInMenuBar)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .padding(16)
                    .modifier(Surface())
                }

                VStack(alignment: .leading, spacing: 9) {
                    sectionTitle("Разрешения")
                    VStack(spacing: 0) {
                        if #available(macOS 15.0, *) {
                            HStack(alignment: .top, spacing: 13) {
                                tileIcon("network")
                                VStack(alignment: .leading, spacing: 9) {
                                    Text("Локальная сеть").fontWeight(.semibold)
                                    LocalNetworkPermissionControls(access: localNetwork)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(16)
                            Divider().padding(.horizontal, 16)
                        }
                        ScreenCapturePermissionRow(controller: screenshots)
                            .padding(16)
                        Divider().padding(.horizontal, 16)
                        MousePermissionRow(controller: mouse)
                            .padding(16)
                    }
                    .modifier(Surface())
                }
            }
            .padding(27)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var network: some View {
        Group {
            if store.profiles.isEmpty {
                VStack(spacing: 11) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 31, weight: .medium))
                        .foregroundStyle(Palette.violet)
                        .frame(width: 65, height: 65)
                        .background(Palette.violet.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityHidden(true)
                    Text("Пока нет прокси").font(.title3.weight(.semibold))
                    Text("Подключите внешний SOCKS5-прокси, чтобы использовать его через локальный порт без ввода пароля в других приложениях.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 315)
                }
                .padding(36)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .modifier(Surface())
                .padding(27)
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(store.profiles) { profile in
                            ProxyCard(profile: profile, store: store) {
                                editor = ProxyEditor(profile: profile)
                            }
                        }
                    }
                    .padding(23)
                }
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.system(size: 15, weight: .semibold))
            .accessibilityAddTraits(.isHeader)
    }

    private func tileIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(Palette.violet)
            .frame(width: 34, height: 34)
            .background(Palette.violet.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }
}

private struct ProxyEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var endpointFocused: Bool
    let existing: ProxyProfile?
    let hasCredentials: Bool
    @ObservedObject var localNetwork: LocalNetworkAccess
    let save: (String, String) throws -> Void
    @ViewState private var line = ""
    @ViewState private var port: String
    @ViewState private var error: String?

    init(existing: ProxyProfile?, hasCredentials: Bool, suggestedPort: String, localNetwork: LocalNetworkAccess,
         save: @escaping (String, String) throws -> Void) {
        self.existing = existing
        self.hasCredentials = hasCredentials
        self.localNetwork = localNetwork
        self.save = save
        _port = State(initialValue: existing.map { String($0.localPort) } ?? suggestedPort)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text(existing == nil ? "Добавить SOCKS5-прокси" : "Изменить прокси")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 6) {
                Text("Внешний прокси").fontWeight(.semibold)
                TextField("socks5://логин:пароль@хост:порт", text: $line)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .autocorrectionDisabled()
                    .focused($endpointFocused)
                    .accessibilityLabel("Строка внешнего SOCKS5-прокси")
                if let existing {
                    Text("Текущий сервер: \(existing.address.display).")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if existing != nil {
                    Text(hasCredentials ? "Оставьте поле пустым, чтобы сохранить текущие данные." :
                            "Введите строку заново, чтобы восстановить логин и пароль.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Форматы ввода: socks5://логин:пароль@хост:порт или хост:порт:логин:пароль.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Локальный порт").fontWeight(.semibold)
                HStack(spacing: 4) {
                    Text("127.0.0.1:").foregroundStyle(.secondary)
                    TextField("1080", text: $port)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 100)
                        .accessibilityLabel("Локальный порт")
                }
                .font(.system(.body, design: .monospaced))
                Text("В другом приложении выберите SOCKS5, укажите 127.0.0.1 и этот порт. Поля логина и пароля оставьте пустыми.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if localNetwork.status != .granted {
                Label("Разрешите доступ к локальной сети во вкладке «Основные».", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Отмена", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Добавить" : "Сохранить") {
                    do {
                        try save(line, port)
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Palette.action)
                .keyboardShortcut(.defaultAction)
                .disabled(localNetwork.status != .granted)
            }
        }
        .padding(25)
        .frame(width: 482)
        .onChange(of: line) { _ in error = nil }
        .onChange(of: port) { _ in error = nil }
        .task { if !hasCredentials { endpointFocused = true } }
    }
}
