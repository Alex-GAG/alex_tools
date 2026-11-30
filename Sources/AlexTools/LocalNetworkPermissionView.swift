import SwiftUI

struct LocalNetworkPermissionControls: View {
    @ObservedObject var access: LocalNetworkAccess

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label {
                Text(access.status.title).fontWeight(.medium)
            } icon: {
                Image(systemName: access.status.symbol)
                    .foregroundStyle(statusColor)
            }

            if access.status != .granted {
                if access.requested {
                    Text("Если окно macOS не появилось, повторно нажмите кнопку и включите AlexTools в разделе «Локальная сеть».")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Запросить доступ") { access.request() }
                    .buttonStyle(.borderedProminent)
                    .tint(Palette.action)
            }
        }
    }

    private var statusColor: Color {
        switch access.status {
        case .checking, .unavailable: return .yellow
        case .denied: return .red
        case .granted: return .green
        }
    }
}

struct LocalNetworkPermissionWindow: View {
    @ObservedObject var access: LocalNetworkAccess

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "network")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(Palette.violet)
                .frame(width: 45, height: 45)
                .background(Palette.violet.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)

            Text("Доступ к локальной сети")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)

            Text("AlexTools запрашивает доступ к локальной сети для подключения к SOCKS5-прокси. Разрешите доступ, чтобы продолжить.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            LocalNetworkPermissionControls(access: access)
        }
        .frame(width: 361, alignment: .leading)
        .padding(27)
    }
}
