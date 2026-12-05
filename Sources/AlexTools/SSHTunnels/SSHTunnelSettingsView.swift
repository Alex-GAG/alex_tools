import SwiftUI

struct SSHTunnelSettingsView: View {
    @ObservedObject var controller: SSHTunnelController
    @ViewState private var alias = ""
    @ViewState private var message: String?
    @ViewState private var pendingRemoval: SSHTunnelProfile?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    TextField("Имя SSH-алиаса", text: $alias)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(add)
                    Button(action: add) { Label("Добавить", systemImage: "plus") }
                        .disabled(alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(14)
                .modifier(Surface())
                if let message {
                    Text(message).font(.caption).foregroundStyle(.red)
                }
                if controller.profiles.isEmpty {
                    Text("Добавь имя из ~/.ssh/config или алиас ssh / autossh из zsh.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                ForEach(controller.profiles) { profile in tunnelRow(profile) }
            }
            .padding(.horizontal, 27)
            .padding(.vertical, 15)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("Удалить туннель?", isPresented: Binding(
            get: { pendingRemoval != nil },
            set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { profile in
            Button("Удалить", role: .destructive) { controller.remove(profile.id); pendingRemoval = nil }
            Button("Отмена", role: .cancel) { pendingRemoval = nil }
        } message: { profile in Text(profile.alias) }
    }

    private func add() {
        do {
            try controller.add(alias)
            alias = ""
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }

    private func tunnelRow(_ profile: SSHTunnelProfile) -> some View {
        let status = controller.statuses[profile.id] ?? .off
        let color: Color = switch status {
        case .connected: Palette.teal
        case .failed: .red
        case .connecting, .retrying: .orange
        default: .secondary
        }
        return HStack(spacing: 12) {
            Image(systemName: "terminal").font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.violet).frame(width: 34, height: 34)
                .background(Palette.violet.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(profile.alias).font(.callout.weight(.semibold))
                Label(status.title, systemImage: status == .connected ? "checkmark.circle.fill" : "circle.fill")
                    .font(.caption).foregroundStyle(color)
                if let detail = status.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Toggle("Туннель \(profile.alias)", isOn: Binding(
                get: { profile.enabled },
                set: { controller.setEnabled($0, for: profile.id) }
            ))
            .toggleStyle(.switch).labelsHidden()
            Button { pendingRemoval = profile } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Удалить туннель")
                .accessibilityLabel("Удалить туннель \(profile.alias)")
        }
        .padding(14)
        .modifier(Surface())
    }
}
