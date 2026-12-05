import AppKit
import Combine
import CoreGraphics
import Network

enum SSHTunnelStatus: Equatable {
    case off, paused, waitingForNetwork, connecting, connected, retrying(Int, String), failed(String)

    var title: String {
        switch self {
        case .off: "Выключен"
        case .paused: "На паузе"
        case .waitingForNetwork: "Ожидает сеть"
        case .connecting: "Подключается"
        case .connected: "Подключён"
        case .retrying(let delay, _): "Повтор через \(delay) с"
        case .failed: "Не подключён"
        }
    }

    var detail: String? {
        switch self {
        case .retrying(_, let reason), .failed(let reason): reason
        default: nil
        }
    }
}

@MainActor
final class SSHTunnelController: ObservableObject {
    private static let preferencesKey = "sshTunnels.profiles"
    @Published private(set) var profiles: [SSHTunnelProfile]
    @Published private(set) var statuses: [UUID: SSHTunnelStatus] = [:]

    private final class Run {
        let folder: URL
        let socket: URL
        let output: URL
        let errors: URL
        let arguments: [String]
        var process: Process?
        var deadline: Task<Void, Never>?
        var stopping = false
        var failure: String?

        init(folder: URL, arguments: [String]) {
            self.folder = folder
            socket = folder.appendingPathComponent("control")
            output = folder.appendingPathComponent("config")
            errors = folder.appendingPathComponent("error")
            self.arguments = arguments
        }
    }

    private let defaults: UserDefaults
    private let executable: URL
    private var runs: [UUID: Run] = [:]
    private var retries: [UUID: Task<Void, Never>] = [:]
    private var failureCounts: [UUID: Int] = [:]
    private var blocked: [UUID: String] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private var lockObservers: [NSObjectProtocol] = []
    private var network: NWPathMonitor?
    private var networkID: UUID?
    private var path: NWPath?
    private var observing = false
    private var asleep = false
    private var displayAsleep = false
    private var onConsole = false
    private var locked = false

    init(defaults: UserDefaults = .standard, executable: URL = URL(fileURLWithPath: "/usr/bin/ssh")) {
        self.defaults = defaults
        self.executable = executable
        profiles = defaults.data(forKey: Self.preferencesKey)
            .flatMap { try? JSONDecoder().decode([SSHTunnelProfile].self, from: $0) } ?? []
    }

    private var active: Bool { observing && onConsole && !locked && !asleep && !displayAsleep }

    func start() {
        guard !observing else { return }
        observing = true
        readConsoleState()
        let workspace = NSWorkspace.shared.notificationCenter
        let watched: [NSNotification.Name] = [
            NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification
        ]
        for name in watched {
            workspaceObservers.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.workspaceChanged(name) }
            })
        }
        for (name, isLocked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            lockObservers.append(DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name(name), object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.locked = isLocked
                    self?.reconcile()
                }
            })
        }
        reconcile()
    }

    func stop() {
        observing = false
        for observer in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        for observer in lockObservers { DistributedNotificationCenter.default().removeObserver(observer) }
        workspaceObservers.removeAll()
        lockObservers.removeAll()
        stopMonitoringNetwork()
        for retry in retries.values { retry.cancel() }
        retries.removeAll()
        for run in runs.values {
            run.deadline?.cancel()
            if let process = run.process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? FileManager.default.removeItem(at: run.folder)
        }
        runs.removeAll()
    }

    func add(_ name: String) throws {
        let profile = try SSHTunnelProfile(alias: name)
        guard !profiles.contains(where: { $0.alias.caseInsensitiveCompare(profile.alias) == .orderedSame }) else {
            throw SSHTunnelError.duplicate
        }
        profiles.append(profile)
        save()
    }

    func setEnabled(_ enabled: Bool, for id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }), profiles[index].enabled != enabled else { return }
        profiles[index].enabled = enabled
        blocked[id] = nil
        failureCounts[id] = nil
        save()
        reconcile()
    }

    func remove(_ id: UUID) {
        profiles.removeAll { $0.id == id }
        save()
        cancel(id)
        statuses[id] = nil
        failureCounts[id] = nil
        blocked[id] = nil
        reconcile()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(profiles) { defaults.set(data, forKey: Self.preferencesKey) }
    }

    private func readConsoleState() {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        onConsole = session?[kCGSessionOnConsoleKey as String] as? Bool ?? false
        if let screenLocked = session?["CGSSessionScreenIsLocked"] as? Bool { locked = screenLocked }
    }

    private func workspaceChanged(_ name: Notification.Name) {
        switch name {
        case NSWorkspace.willSleepNotification: asleep = true
        case NSWorkspace.didWakeNotification:
            asleep = false
            readConsoleState()
        case NSWorkspace.screensDidSleepNotification: displayAsleep = true
        case NSWorkspace.screensDidWakeNotification:
            displayAsleep = false
            readConsoleState()
        case NSWorkspace.sessionDidResignActiveNotification: onConsole = false
        case NSWorkspace.sessionDidBecomeActiveNotification: readConsoleState()
        default: break
        }
        reconcile()
    }

    private func reconcile() {
        if active, profiles.contains(where: \.enabled) {
            startMonitoringNetwork()
        } else {
            stopMonitoringNetwork()
        }
        for profile in profiles {
            let id = profile.id
            if !profile.enabled {
                update(.off, for: id)
                cancel(id)
            } else if !active {
                update(.paused, for: id)
                cancel(id)
            } else if path?.status != .satisfied {
                update(.waitingForNetwork, for: id)
                cancel(id)
            } else if let reason = blocked[id] {
                update(.failed(reason), for: id)
            } else if runs[id] == nil, retries[id] == nil {
                connect(profile)
            }
        }
    }

    private func startMonitoringNetwork() {
        guard network == nil else { return }
        let monitor = NWPathMonitor()
        let id = UUID()
        network = monitor
        networkID = id
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                guard let self, self.networkID == id else { return }
                let previous = self.path
                self.path = path
                if let previous, previous != path {
                    for profile in self.profiles where profile.enabled && self.blocked[profile.id] == nil {
                        if path.status == .satisfied {
                            self.failureCounts[profile.id] = nil
                            self.update(.connecting, for: profile.id)
                        }
                        self.cancel(profile.id)
                    }
                }
                self.reconcile()
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.alextools.ssh.network", qos: .utility))
    }

    private func stopMonitoringNetwork() {
        networkID = nil
        network?.cancel()
        network = nil
        path = nil
    }

    private func connect(_ profile: SSHTunnelProfile) {
        let id = profile.id
        do {
            let arguments = try SSHTunnelCommand.arguments(for: profile.alias)
            let folder = URL(fileURLWithPath: "/tmp/alextools-ssh-" + UUID().uuidString.prefix(16), isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let run = Run(folder: folder, arguments: arguments)
            runs[id] = run
            update(.connecting, for: id)
            launch(run, for: id, inspecting: true)
        } catch {
            block(id, reason: error.localizedDescription)
        }
    }

    private func launch(_ run: Run, for id: UUID, inspecting: Bool) {
        let process = Process()
        process.executableURL = executable
        let options = [
            "-n", "-N", "-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
            "-o", "ExitOnForwardFailure=yes", "-o", "ConnectTimeout=10", "-o", "ConnectionAttempts=1",
            "-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=2", "-o", "LogLevel=ERROR",
            "-o", "ControlMaster=yes", "-o", "ControlPersist=no", "-o", "ControlPath=\(run.socket.path)",
            "-o", "ForkAfterAuthentication=no", "-o", "PermitLocalCommand=no"
        ]
        process.arguments = (inspecting ? ["-G"] : []) + options + run.arguments
        process.standardInput = FileHandle.nullDevice
        do {
            process.standardOutput = inspecting ? try outputHandle(run.output) : FileHandle.nullDevice
            process.standardError = try outputHandle(run.errors)
            run.process = process
            process.terminationHandler = { [weak self, weak run] process in
                Task { @MainActor in
                    guard let self, let run else { return }
                    self.finished(process, run: run, id: id, inspecting: inspecting)
                }
            }
            try process.run()
            watchConnection(run, id: id, inspecting: inspecting)
        } catch {
            clean(run, id: id)
            block(id, reason: error.localizedDescription)
        }
    }

    private func outputHandle(_ url: URL) throws -> FileHandle {
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 0)
        return handle
    }

    private func watchConnection(_ run: Run, id: UUID, inspecting: Bool) {
        run.deadline = Task { [weak self, weak run] in
            let deadline = ContinuousClock.now + .seconds(inspecting ? 12 : 25)
            while !Task.isCancelled, let self, let run, self.runs[id] === run {
                if !inspecting, FileManager.default.fileExists(atPath: run.socket.path) {
                    self.update(.connected, for: id)
                    return
                }
                if ContinuousClock.now >= deadline {
                    run.failure = inspecting ? "Не удалось прочитать настройки SSH за 12 секунд." : "SSH не подключился за 25 секунд."
                    self.terminate(run)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        }
    }

    private func finished(_ process: Process, run: Run, id: UUID, inspecting: Bool) {
        guard runs[id] === run, run.process === process else { return }
        run.deadline?.cancel()
        run.deadline = nil
        if run.stopping, run.failure == nil {
            clean(run, id: id)
            reconcile()
            return
        }
        if inspecting, process.terminationStatus == 0, run.failure == nil {
            let configuration = (try? String(contentsOf: run.output, encoding: .utf8)) ?? ""
            try? FileManager.default.removeItem(at: run.output)
            if SSHTunnelCommand.hasForwarding(configuration) {
                launch(run, for: id, inspecting: false)
            } else {
                clean(run, id: id)
                block(id, reason: SSHTunnelError.noForwarding.localizedDescription)
            }
            return
        }
        let diagnostic = (try? String(contentsOf: run.errors, encoding: .utf8)) ?? ""
        let connected = statuses[id] == .connected
        let message = run.failure ?? usefulError(diagnostic)
        clean(run, id: id)
        let lower = diagnostic.lowercased()
        if (inspecting && run.failure == nil) ||
            ["permission denied", "host key verification failed", "remote host identification has changed",
             "address already in use", "bad configuration option"].contains(where: lower.contains) {
            block(id, reason: message)
        } else {
            retry(id, reason: message, reset: connected)
        }
    }

    private func usefulError(_ diagnostic: String) -> String {
        let lines = diagnostic.split(whereSeparator: \.isNewline).filter { !$0.isEmpty }
        let actionable = lines.first { line in
            let lower = line.lowercased()
            return lower.contains("permission denied") || lower.contains("address already in use") || lower.contains("host key")
        }
        return (actionable ?? lines.last).map { String($0.prefix(280)) } ?? "SSH-соединение завершилось."
    }

    private func retry(_ id: UUID, reason: String, reset: Bool) {
        guard active, path?.status == .satisfied, profiles.contains(where: { $0.id == id && $0.enabled }) else {
            reconcile()
            return
        }
        let count = reset ? 0 : (failureCounts[id] ?? 0)
        let delay = min(120, 5 * (1 << min(count, 5)))
        failureCounts[id] = min(count + 1, 5)
        update(.retrying(delay, reason), for: id)
        retries[id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self else { return }
            self.retries[id] = nil
            self.reconcile()
        }
    }

    private func block(_ id: UUID, reason: String) {
        blocked[id] = reason
        update(.failed(reason), for: id)
    }

    private func update(_ status: SSHTunnelStatus, for id: UUID) {
        if statuses[id] != status { statuses[id] = status }
    }

    private func cancel(_ id: UUID) {
        retries.removeValue(forKey: id)?.cancel()
        guard let run = runs[id] else { return }
        run.failure = nil
        terminate(run)
    }

    private func terminate(_ run: Run) {
        guard !run.stopping, let process = run.process else { return }
        run.stopping = true
        run.deadline?.cancel()
        if process.isRunning { process.terminate() }
        run.deadline = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    private func clean(_ run: Run, id: UUID) {
        runs[id] = nil
        try? FileManager.default.removeItem(at: run.folder)
    }
}
