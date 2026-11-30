import AppKit
import Foundation
import Network
import RelayCore

enum ProxyRunState {
    case off, starting, listening, failed(String)

    var label: String {
        switch self {
        case .off: return "Выключен"
        case .starting: return "Запуск…"
        case .listening: return "Запущен"
        case .failed: return "Ошибка"
        }
    }
}

enum ProbeState {
    case running, success(Int), failed(String)
}

struct TrafficDay: Identifiable {
    let date: Date
    let count: TrafficCount
    var id: Date { date }
}

@MainActor
final class ProxyStore: ObservableObject {
    @Published private(set) var profiles: [ProxyProfile] = []
    @Published private(set) var status: [UUID: ProxyRunState] = [:]
    @Published private(set) var probes: [UUID: ProbeState] = [:]
    @Published private(set) var traffic: RelayService.TrafficBatch = [:]
    @Published var message: String?

    private let files = AppFiles()
    private lazy var vault = ProxyVault(directory: files.directory)
    private var records: [ProxyRecord] = []
    private let relay = RelayService()
    private var tokens: [UUID: UUID] = [:]
    private var probeTokens: [UUID: UUID] = [:]
    private var storageError: Error?
    private var trafficWritable = true
    private var trafficDirty = false
    private var networkAllowed = false

    init() {
        do {
            records = try vault.load()
            profiles = records.map(\.profile)
        } catch {
            storageError = error
            message = "Не удалось прочитать сохранённые прокси. \(error.localizedDescription)"
        }
        do {
            traffic = try files.read(RelayService.TrafficBatch.self, from: "traffic.json", default: [:])
        } catch {
            trafficWritable = false
            if message == nil { message = "Не удалось прочитать историю трафика. \(error.localizedDescription)" }
        }
    }

    func setNetworkAccess(_ allowed: Bool) {
        guard allowed != networkAllowed else { return }
        networkAllowed = allowed
        for profile in profiles where profile.enabled {
            if allowed { start(profile) }
            else { stop(profile.id) }
        }
        if !allowed {
            for id in Array(probeTokens.keys) { cancelProbe(id) }
            collectTraffic()
        }
    }

    func suggestPort() -> String {
        let used = Set(profiles.map(\.localPort))
        return (1080...UInt16.max).first { !used.contains($0) }.map(String.init) ?? ""
    }

    func hasCredentials(_ profile: ProxyProfile) -> Bool {
        records.first(where: { $0.id == profile.id })?.credentials != nil
    }

    func save(existing: ProxyProfile?, line: String, port input: String) throws -> ProxyProfile {
        guard networkAllowed else { throw ProxyError.localNetworkDenied }
        guard let port = UInt16(input.trimmingCharacters(in: .whitespacesAndNewlines)), port > 0 else {
            throw ProxyError.invalidInput("Укажите локальный порт от 1 до 65535.")
        }
        guard !profiles.contains(where: { $0.localPort == port && $0.id != existing?.id }) else {
            throw ProxyError.invalidInput("Этот локальный порт уже назначен другому прокси.")
        }

        let credentials: ProxyCredentials
        let address: ProxyAddress
        if let existing, line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            address = existing.address
            credentials = try credentialsForProxy(existing.id)
        } else {
            (address, credentials) = try ProxyAddress.parse(line)
        }
        let profile = ProxyProfile(
            id: existing?.id ?? UUID(), address: address, localPort: port,
            enabled: existing?.enabled ?? true
        )
        let record = ProxyRecord(profile: profile, credentials: credentials)
        var updated = records
        if let index = updated.firstIndex(where: { $0.id == profile.id }) {
            updated[index] = record
        } else {
            updated.append(record)
        }
        try persist(updated)
        cancelProbe(profile.id)
        if profile.enabled { start(profile) }
        return profile
    }

    func setEnabled(_ profile: ProxyProfile, _ value: Bool) {
        guard let index = records.firstIndex(where: { $0.id == profile.id }) else { return }
        var updated = records
        updated[index].profile.enabled = value
        do {
            try persist(updated)
            value ? start(updated[index].profile) : stop(profile.id)
        } catch {
            message = "Не удалось сохранить изменения. \(error.localizedDescription)"
        }
    }

    func retry(_ profile: ProxyProfile) { start(profile) }

    func delete(_ profile: ProxyProfile) {
        do {
            try persist(records.filter { $0.id != profile.id })
        } catch {
            message = "Не удалось удалить прокси. \(error.localizedDescription)"
            return
        }
        stop(profile.id)
        status.removeValue(forKey: profile.id)
        cancelProbe(profile.id)
        traffic.removeValue(forKey: profile.id)
        trafficDirty = true
        collectTraffic()
    }

    func check(_ profile: ProxyProfile) {
        guard networkAllowed else { return }
        do {
            let credentials = try credentialsForProxy(profile.id)
            let token = UUID()
            probeTokens[profile.id] = token
            probes[profile.id] = .running
            relay.probe(id: profile.id, address: profile.address, credentials: credentials) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, self.probeTokens[profile.id] == token else { return }
                    switch result {
                    case .success(let duration): self.probes[profile.id] = .success(duration)
                    case .failure(let error): self.probes[profile.id] = .failed(Self.describe(error))
                    }
                }
            }
        } catch {
            probes[profile.id] = .failed(error.localizedDescription)
        }
    }

    func collectTraffic() {
        let batch = relay.drainTraffic()
        let cutoff = day(-89)
        let validIDs = Set(profiles.map(\.id))
        var updated = traffic
        for (id, dates) in batch where validIDs.contains(id) {
            for (date, count) in dates { updated[id, default: [:]][date, default: TrafficCount()].add(count) }
        }
        for (id, dates) in updated {
            let kept = dates.filter { $0.key >= cutoff }
            updated[id] = kept.isEmpty ? nil : kept
        }
        if updated != traffic {
            traffic = updated
            trafficDirty = true
        }
        guard trafficDirty, trafficWritable else { return }
        do {
            try files.write(traffic, to: "traffic.json")
            trafficDirty = false
        } catch {
            if message == nil { message = "Не удалось сохранить историю трафика. \(error.localizedDescription)" }
        }
    }

    func days(for id: UUID, count: Int) -> [TrafficDay] {
        let history = traffic[id] ?? [:]
        return (0..<count).reversed().map { offset in
            let date = day(-offset)
            return TrafficDay(date: date, count: history[date] ?? TrafficCount())
        }
    }

    private func day(_ offset: Int) -> Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        return calendar.date(byAdding: .day, value: offset, to: today) ?? today
    }

    private func persist(_ updated: [ProxyRecord]) throws {
        if let storageError { throw storageError }
        try vault.save(updated, replacing: records)
        records = updated
        profiles = updated.map(\.profile)
    }

    private func credentialsForProxy(_ id: UUID) throws -> ProxyCredentials {
        guard let credentials = records.first(where: { $0.id == id })?.credentials else {
            throw ProxyError.invalidInput("Введите полную строку прокси с логином и паролем через «Изменить».")
        }
        return credentials
    }

    private func start(_ profile: ProxyProfile) {
        guard networkAllowed else { return }
        do {
            let credentials = try credentialsForProxy(profile.id)
            let token = UUID()
            tokens[profile.id] = token
            status[profile.id] = .starting
            relay.start(id: profile.id, port: profile.localPort, address: profile.address, credentials: credentials) { [weak self] state in
                DispatchQueue.main.async {
                    guard let self, self.tokens[profile.id] == token else { return }
                    switch state {
                    case .starting: self.status[profile.id] = .starting
                    case .listening: self.status[profile.id] = .listening
                    case .failed(let error): self.status[profile.id] = .failed(Self.describe(error))
                    }
                }
            }
        } catch {
            stop(profile.id)
            status[profile.id] = .failed(error.localizedDescription)
        }
    }

    private func stop(_ id: UUID) {
        tokens.removeValue(forKey: id)
        status[id] = .off
        relay.stop(id: id)
    }

    private func cancelProbe(_ id: UUID) {
        probeTokens.removeValue(forKey: id)
        probes.removeValue(forKey: id)
        relay.cancelProbe(id: id)
    }

    private static func describe(_ error: Error) -> String {
        if let network = error as? NWError {
            switch network {
            case .posix(.EADDRINUSE): return "Локальный порт занят другим приложением."
            case .posix(.ECONNREFUSED): return "Сервер отклонил подключение. Проверьте адрес и порт."
            case .posix(.EACCES), .posix(.EPERM):
                return "Подключение заблокировано macOS. Проверьте разрешение «Локальная сеть» в основных настройках."
            default: break
            }
        }
        return error.localizedDescription
    }
}
