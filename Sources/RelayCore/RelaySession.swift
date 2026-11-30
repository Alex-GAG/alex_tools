import Foundation
import Network

public enum TrafficDirection {
    case incoming, outgoing
}

private func endpoint(_ address: ProxyAddress) -> (NWEndpoint.Host, NWEndpoint.Port) {
    (NWEndpoint.Host(address.host), NWEndpoint.Port(rawValue: address.port)!)
}

final class RelaySession {
    private let local: NWConnection
    private let remote: NWConnection
    private let credentials: ProxyCredentials
    private let queue: DispatchQueue
    private let traffic: (TrafficDirection, Int) -> Void
    private let closed: () -> Void
    private var timeout: DispatchWorkItem?
    private var completedDirections = 0
    private var stopped = false

    init(
        local: NWConnection,
        address: ProxyAddress,
        credentials: ProxyCredentials,
        queue: DispatchQueue,
        traffic: @escaping (TrafficDirection, Int) -> Void,
        closed: @escaping () -> Void
    ) {
        self.local = local
        let (host, port) = endpoint(address)
        self.remote = NWConnection(host: host, port: port, using: .tcp)
        self.credentials = credentials
        self.queue = queue
        self.traffic = traffic
        self.closed = closed
    }

    func start() {
        setDeadline { [weak self] in self?.stop() }
        local.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.negotiate()
            case .failed, .cancelled: self?.stop()
            default: break
            }
        }
        local.start(queue: queue)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        timeout?.cancel()
        local.cancel()
        remote.cancel()
        closed()
    }

    private func setDeadline(_ action: @escaping () -> Void) {
        timeout?.cancel()
        let work = DispatchWorkItem(block: action)
        timeout = work
        queue.asyncAfter(deadline: .now() + 15, execute: work)
    }

    private func negotiate() {
        local.readExactly(2) { [weak self] result in
            guard let self, !self.stopped else { return }
            guard case .success(let greeting) = result, greeting[0] == 5, greeting[1] > 0 else {
                self.stop()
                return
            }
            self.local.readExactly(Int(greeting[1])) { [weak self] result in
                guard let self, !self.stopped else { return }
                guard case .success(let methods) = result else { self.stop(); return }
                let accepted = methods.contains(0)
                self.local.write(Data([5, accepted ? 0 : 255])) { [weak self] result in
                    guard let self, !self.stopped else { return }
                    guard accepted, case .success = result else { self.stop(); return }
                    self.readRequest()
                }
            }
        }
    }

    private func readRequest() {
        SOCKS.readFrame(from: local) { [weak self] result in
            guard let self, !self.stopped else { return }
            switch result {
            case .success(let frame):
                guard frame[0] == 5, frame[2] == 0 else { self.reject(1); return }
                guard frame[1] == 1 else { self.reject(7); return }
                self.connect(frame)
            case .failure(let error):
                if case ProxyError.denied(let code) = error { self.reject(code) }
                else { self.stop() }
            }
        }
    }

    private func connect(_ request: Data) {
        setDeadline { [weak self] in self?.reject(6) }
        remote.stateUpdateHandler = { [weak self] state in
            guard let self, !self.stopped else { return }
            switch state {
            case .ready:
                SOCKS.connect(via: self.remote, credentials: self.credentials, request: request) { [weak self] result in
                    self?.connected(result)
                }
            case .failed(let error):
                if self.timeout != nil { self.connected(.failure(error)) }
                else { self.stop() }
            default: break
            }
        }
        remote.start(queue: queue)
    }

    private func connected(_ result: Result<Data, Error>) {
        guard !stopped, timeout != nil else { return }
        timeout?.cancel()
        timeout = nil
        switch result {
        case .failure: reject(1)
        case .success(let response):
            if response[1] == 0 {
                // Let the forwarding callbacks drain buffered data before closing either stream.
                local.stateUpdateHandler = nil
                remote.stateUpdateHandler = nil
            }
            local.write(response) { [weak self] result in
                guard let self, !self.stopped else { return }
                guard response[1] == 0, case .success = result else { self.stop(); return }
                self.pipe(from: self.local, to: self.remote, direction: .outgoing)
                self.pipe(from: self.remote, to: self.local, direction: .incoming)
            }
        }
    }

    private func reject(_ code: UInt8) {
        timeout?.cancel()
        timeout = nil
        remote.cancel()
        local.write(SOCKS.reply(code)) { [weak self] _ in self?.stop() }
    }

    private func pipe(from source: NWConnection, to destination: NWConnection, direction: TrafficDirection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, eof, error in
            guard let self, !self.stopped else { return }
            guard error == nil else { self.stop(); return }
            let forward: () -> Void = {
                if eof { self.finishWriting(to: destination) }
                else { self.pipe(from: source, to: destination, direction: direction) }
            }
            if let data, !data.isEmpty {
                destination.write(data) { [weak self] result in
                    guard let self, !self.stopped else { return }
                    guard case .success = result else { self.stop(); return }
                    self.traffic(direction, data.count)
                    forward()
                }
            } else {
                forward()
            }
        }
    }

    private func finishWriting(to connection: NWConnection) {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] error in
            guard let self, !self.stopped else { return }
            guard error == nil else { self.stop(); return }
            self.completedDirections += 1
            if self.completedDirections == 2 { self.stop() }
        })
    }
}

final class ProxyProbe {
    private static let target = "example.com"
    private let remote: NWConnection
    private let queue: DispatchQueue
    private let credentials: ProxyCredentials
    private let completion: Completion<Int>
    private var timeout: DispatchWorkItem?
    private var finished = false
    private let started = DispatchTime.now().uptimeNanoseconds

    init(address: ProxyAddress, credentials: ProxyCredentials, queue: DispatchQueue, completion: @escaping Completion<Int>) {
        let (host, port) = endpoint(address)
        self.remote = NWConnection(host: host, port: port, using: .tcp)
        self.queue = queue
        self.credentials = credentials
        self.completion = completion
    }

    func start() {
        let timer = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let denied = self.remote.currentPath?.unsatisfiedReason == .localNetworkDenied
            self.finish(.failure(denied ? ProxyError.localNetworkDenied : ProxyError.timeout))
        }
        timeout = timer
        queue.asyncAfter(deadline: .now() + 12, execute: timer)
        remote.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.request()
            case .failed(let error): self?.finish(.failure(error))
            default: break
            }
        }
        remote.start(queue: queue)
    }

    func cancel() {
        finish(.failure(CancellationError()))
    }

    private func request() {
        let host = Self.target.utf8
        var frame = Data([5, 1, 0, 3, UInt8(host.count)])
        frame.append(contentsOf: host)
        frame.append(contentsOf: [0, 80])
        SOCKS.connect(via: remote, credentials: credentials, request: frame) { [weak self] result in
            guard let self, !self.finished else { return }
            switch result {
            case .failure(let error): self.finish(.failure(error))
            case .success(let reply) where reply[1] != 0:
                self.finish(.failure(ProxyError.denied(reply[1])))
            case .success:
                let request = "HEAD / HTTP/1.1\r\nHost: \(Self.target)\r\nConnection: close\r\n\r\n"
                self.remote.exchange(Data(request.utf8), expecting: 12) { [weak self] result in
                    guard let self else { return }
                    self.finish(result.flatMap { bytes in
                        let status = String(decoding: bytes.suffix(3), as: UTF8.self)
                        guard bytes.starts(with: Data("HTTP/1.".utf8)), bytes[8] == 32,
                              let code = Int(status), (100...599).contains(code) else {
                            return .failure(ProxyError.invalidReply)
                        }
                        return .success(Int((DispatchTime.now().uptimeNanoseconds - self.started) / 1_000_000))
                    })
                }
            }
        }
    }

    private func finish(_ result: Result<Int, Error>) {
        guard !finished else { return }
        finished = true
        timeout?.cancel()
        remote.cancel()
        completion(result)
    }
}
