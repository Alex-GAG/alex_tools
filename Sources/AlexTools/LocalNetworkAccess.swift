import AppKit
import Darwin

enum LocalNetworkStatus: Equatable {
    case checking, denied, granted, unavailable

    var title: String {
        switch self {
        case .checking: return "Проверка доступа…"
        case .denied: return "Разрешение не выдано"
        case .granted: return "Разрешение выдано"
        case .unavailable: return "Не удалось проверить доступ"
        }
    }

    var symbol: String {
        switch self {
        case .checking, .unavailable: return "clock.fill"
        case .denied: return "xmark.circle.fill"
        case .granted: return "checkmark.circle.fill"
        }
    }
}

@MainActor
final class LocalNetworkAccess: ObservableObject {
    @Published private(set) var status: LocalNetworkStatus = .checking
    @Published private(set) var requested = false
    var statusChanged: ((LocalNetworkStatus) -> Void)?

    private let check: () -> LocalNetworkStatus
    private var refreshTimer: Timer?
    private var previouslyGranted = false

    init(check: @escaping () -> LocalNetworkStatus = LocalNetworkAccess.checkLocalConnection) {
        self.check = check
    }

    func start() {
        refresh()
        guard #available(macOS 15.0, *) else { return }

        let timer = Timer(timeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 0.4
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    func stop() {
        refreshTimer?.invalidate()
    }

    func refresh() {
        guard #available(macOS 15.0, *) else {
            setStatus(.granted)
            return
        }

        let result = check()
        // Loss of a network route alone does not mean macOS revoked a confirmed grant.
        if result != .unavailable || status == .checking {
            setStatus(result)
        }
    }

    func request() {
        let openSettings = requested || previouslyGranted
        requested = true
        refresh()

        if openSettings, status != .granted,
           let settings = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension") {
            NSWorkspace.shared.open(settings)
        }
    }

    private func setStatus(_ value: LocalNetworkStatus) {
        guard value != status else { return }
        status = value
        if value == .granted {
            requested = false
            previouslyGranted = true
        }
        statusChanged?(value)
    }

    // Connecting a UDP socket to an on-link address checks the system policy without sending data.
    nonisolated static func checkLocalConnection() -> LocalNetworkStatus {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let interfaces else { return .unavailable }
        defer { freeifaddrs(interfaces) }

        let requiredFlags = UInt32(IFF_UP | IFF_RUNNING | IFF_BROADCAST)
        let addresses = sequence(first: interfaces, next: { $0.pointee.ifa_next })
            .map(\.pointee)
            .filter { $0.ifa_flags & requiredFlags == requiredFlags }
        var denied = false
        for interface in addresses {
            guard let address = interface.ifa_addr,
                  address.pointee.sa_family == AF_INET6,
                  address.pointee.sa_len >= MemoryLayout<sockaddr_in6>.size else { continue }

            var target = UnsafeRawPointer(address).load(as: sockaddr_in6.self)
            let isLinkLocal = withUnsafeBytes(of: target.sin6_addr) { $0[0] == 0xfe && $0[1] & 0xc0 == 0x80 }
            guard isLinkLocal else { continue }
            target.sin6_port = UInt16(9).bigEndian
            if target.sin6_scope_id == 0 { target.sin6_scope_id = if_nametoindex(interface.ifa_name) }
            withUnsafeMutableBytes(of: &target.sin6_addr) { bytes in
                for index in 8..<16 { bytes[index] = .random(in: 0...255) }
            }

            let result = withUnsafePointer(to: &target) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1, connectLocally)
            }
            if result == .granted { return .granted }
            denied = denied || result == .denied
        }
        if denied { return .denied }

        for interface in addresses {
            guard let address = interface.ifa_addr, let netmask = interface.ifa_netmask,
                  address.pointee.sa_family == AF_INET,
                  address.pointee.sa_len >= MemoryLayout<sockaddr_in>.size else { continue }

            var target = UnsafeRawPointer(address).load(as: sockaddr_in.self)
            let mask = UInt32(bigEndian: UnsafeRawPointer(netmask).load(as: sockaddr_in.self).sin_addr.s_addr)
            let local = UInt32(bigEndian: target.sin_addr.s_addr)
            let network = local & mask
            let hostBits = ~mask
            guard hostBits >= 3 else { continue }
            let midpoint = network + hostBits / 2
            target.sin_addr.s_addr = (midpoint == local ? midpoint + 1 : midpoint).bigEndian
            target.sin_port = UInt16(9).bigEndian

            let result = withUnsafePointer(to: &target) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1, connectLocally)
            }
            if result == .granted { return .granted }
            denied = denied || result == .denied
        }
        return denied ? .denied : .unavailable
    }

    nonisolated private static func connectLocally(_ address: UnsafePointer<sockaddr>) -> LocalNetworkStatus {
        let descriptor = socket(Int32(address.pointee.sa_family), SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return .unavailable }
        defer { close(descriptor) }
        if connect(descriptor, address, socklen_t(address.pointee.sa_len)) == 0 { return .granted }
        switch errno {
        case EHOSTUNREACH, EACCES, EPERM: return .denied
        default: return .unavailable
        }
    }
}
