import Foundation
import Network

public struct TrafficCount: Codable, Equatable {
    public private(set) var incoming: UInt64 = 0
    public private(set) var outgoing: UInt64 = 0

    public init() {}

    public mutating func add(_ count: TrafficCount) {
        incoming += count.incoming
        outgoing += count.outgoing
    }

    mutating func record(_ direction: TrafficDirection, bytes: Int) {
        switch direction {
        case .incoming: incoming += UInt64(bytes)
        case .outgoing: outgoing += UInt64(bytes)
        }
    }
}

public enum ListenerState {
    case starting, listening, failed(Error)
}

public final class RelayService {
    public typealias TrafficBatch = [UUID: [Date: TrafficCount]]

    private struct Configuration {
        let port: UInt16
        let address: ProxyAddress
        let credentials: ProxyCredentials
        let update: (ListenerState) -> Void
    }

    private final class Listener {
        let network: NWListener
        var configuration: Configuration
        var state: ListenerState = .starting
        var cancelling = false
        var sessions: [UUID: RelaySession] = [:]

        init(network: NWListener, configuration: Configuration) {
            self.network = network
            self.configuration = configuration
        }

        func closeSessions() {
            let active = sessions.values
            sessions.removeAll()
            for session in active { session.stop() }
        }
    }

    private let queue = DispatchQueue(label: "com.alextools.relay", qos: .userInitiated)
    private var desired: [UUID: Configuration] = [:]
    private var listeners: [UUID: Listener] = [:]
    private var probes: [UUID: ProxyProbe] = [:]
    private var traffic: TrafficBatch = [:]

    public init() {}

    public func start(
        id: UUID, port: UInt16, address: ProxyAddress, credentials: ProxyCredentials,
        update: @escaping (ListenerState) -> Void
    ) {
        queue.async {
            let configuration = Configuration(port: port, address: address, credentials: credentials, update: update)
            self.desired[id] = configuration
            self.apply(id: id)
        }
    }

    public func stop(id: UUID) {
        queue.async {
            self.desired.removeValue(forKey: id)
            self.apply(id: id)
        }
    }

    public func probe(
        id: UUID, address: ProxyAddress, credentials: ProxyCredentials,
        completion: @escaping (Result<Int, Error>) -> Void
    ) {
        queue.async { [self] in
            self.probes[id]?.cancel()
            let probe = ProxyProbe(address: address, credentials: credentials, queue: self.queue) { [weak self] result in
                self?.probes.removeValue(forKey: id)
                completion(result)
            }
            self.probes[id] = probe
            probe.start()
        }
    }

    public func cancelProbe(id: UUID) {
        queue.async { self.probes[id]?.cancel() }
    }

    public func drainTraffic() -> TrafficBatch {
        queue.sync {
            let batch = traffic
            traffic.removeAll(keepingCapacity: true)
            return batch
        }
    }

    private func apply(id: UUID) {
        let configuration = desired[id]
        if let listener = listeners[id] {
            guard !listener.cancelling else { return }
            if let configuration, configuration.port == listener.configuration.port {
                if configuration.address != listener.configuration.address ||
                    configuration.credentials != listener.configuration.credentials {
                    listener.closeSessions()
                }
                listener.configuration = configuration
                configuration.update(listener.state)
            } else {
                retire(listener)
            }
            return
        }
        guard let configuration else { return }

        do {
            guard let port = NWEndpoint.Port(rawValue: configuration.port), configuration.port > 0 else {
                throw ProxyError.invalidInput("Укажите локальный порт от 1 до 65535.")
            }
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
            let network = try NWListener(using: parameters)
            let listener = Listener(network: network, configuration: configuration)

            network.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, let listener else { return }
                self.updateListener(id: id, listener: listener, state: state)
            }
            network.newConnectionHandler = { [weak self, weak listener] connection in
                guard let self, let listener, !listener.cancelling else { connection.cancel(); return }
                self.accept(connection, listener: listener, id: id)
            }

            listeners[id] = listener
            configuration.update(.starting)
            network.start(queue: queue)
        } catch {
            desired.removeValue(forKey: id)
            configuration.update(.failed(error))
        }
    }

    private func updateListener(id: UUID, listener: Listener, state: NWListener.State) {
        switch state {
        case .ready where !listener.cancelling:
            listener.state = .listening
            listener.configuration.update(.listening)
        case .waiting(let error) where !listener.cancelling,
             .failed(let error) where !listener.cancelling:
            desired.removeValue(forKey: id)
            listener.configuration.update(.failed(error))
            retire(listener)
        case .cancelled:
            listeners.removeValue(forKey: id)
            apply(id: id)
        default: break
        }
    }

    private func retire(_ listener: Listener) {
        listener.cancelling = true
        listener.closeSessions()
        listener.network.cancel()
    }

    private func accept(_ connection: NWConnection, listener: Listener, id: UUID) {
        guard case .hostPort(host: .ipv4(let peer), port: _) = connection.endpoint, peer.rawValue.first == 127 else {
            connection.cancel()
            return
        }
        let sessionID = UUID()
        let session = RelaySession(
            local: connection, address: listener.configuration.address,
            credentials: listener.configuration.credentials, queue: queue,
            traffic: { [weak self] direction, bytes in
                let day = Calendar.current.startOfDay(for: .now)
                self?.traffic[id, default: [:]][day, default: TrafficCount()].record(direction, bytes: bytes)
            },
            closed: { [weak listener] in listener?.sessions.removeValue(forKey: sessionID) }
        )
        listener.sessions[sessionID] = session
        session.start()
    }
}
