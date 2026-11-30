import Darwin
import Foundation

@main
struct RelayTests {
    static func main() async {
        do {
            try parsesCanonicalURIAndEncodedCredentials()
            print("PASS URI and provider format parsing")
            try await relaysTwoPortsAndChecksTheUpstream()
            print("PASS two loopback ports, TCP half-close, traffic counts, and upstream checks")
        } catch {
            print("FAIL: \(error)")
            exit(EXIT_FAILURE)
        }
    }
}

private struct TestFailure: Error, CustomStringConvertible {
    let description: String

    init(_ description: String) { self.description = description }
}

private func expect(_ value: @autoclosure () throws -> Bool, line: UInt = #line) throws {
    guard try value() else { throw TestFailure("Unexpected result at line \(line)") }
}

private func parsesCanonicalURIAndEncodedCredentials() throws {
    let (address, credentials) = try ProxyAddress.parse("socks5://инженер:p%40ss%3Aword@[::1]:65535")
    try expect(address.display == "[::1]:65535")
    try expect(credentials.username == "инженер")
    try expect(credentials.password == "p@ss:word")
    try expect(try ProxyAddress.parse("user:password@localhost:1080").0.host == "localhost")

    let (vendorAddress, vendorCredentials) = try ProxyAddress.parse(" \n proxy.example:3128:user:p@ss:50% \n")
    try expect(vendorAddress.display == "proxy.example:3128")
    try expect(vendorCredentials.username == "user")
    try expect(vendorCredentials.password == "p@ss:50%")
    try expect(try ProxyAddress.parse("socks5://[2001:db8::1]:41000:user:plain").0.display == "[2001:db8::1]:41000")
    try expect(try ProxyAddress.parse("SOCKS5H://user:p%25ss@proxy.example:1080/").1.password == "p%ss")
    try expect(try ProxyAddress.parse("socks5://user:123:word@proxy.example:1080").1.password == "123:word")
    try expect(try ProxyAddress.parse("socks5://user:p://ass@proxy.example:1080").1.password == "p://ass")

    for malformed in ["http://u:p@host:1080", "socks5://host:1080", "socks5://u:p@host:0",
                      "socks5://u:p@host:65536", "socks5://u:@host:1080", "socks5://u:p@host:1080/path",
                      "host:0:u:p", "[::1]:65536:u:p", "host:1080::pass", "host:1080:user:",
                      "proxy.example:1080:user:fake@other.example:1080", "host:1080:user:one\ntwo"] {
        do {
            _ = try ProxyAddress.parse(malformed)
            throw TestFailure("Accepted an invalid proxy URI")
        } catch is ProxyError {
        }
    }
}

private func relaysTwoPortsAndChecksTheUpstream() async throws {
    let server = try Socket.listen()
    defer { server.close() }
    let serverPort = try server.boundPort()
    let (address, credentials) = try ProxyAddress.parse("127.0.0.1:\(serverPort):user:secret")
    let service = RelayService()
    let first = UUID()
    let second = UUID()
    defer {
        service.stop(id: first)
        service.stop(id: second)
    }

    let firstPort = try await start(service, id: first, address: address, credentials: credentials)
    let secondPort = try await start(service, id: second, address: address, credentials: credentials)
    try expect(firstPort != secondPort)

    let payload = Data((0 ..< 150_000).map { UInt8($0 % 251) })
    let requests = [
        Data([5, 1, 0, 3, 4, 116, 101, 115, 116, 0, 81]),
        Data([5, 1, 0, 4] + Array(repeating: 0, count: 15) + [1, 0, 82])
    ]

    async let fixture: Void = serve(server, requests: requests, secret: credentials, payload: payload)
    for (port, request) in zip([firstPort, secondPort], requests) {
        let socket = try Socket.connect(port)
        defer { socket.close() }
        try socket.write(Data([5]))
        try socket.write(Data([1, 0]))
        try expect(try socket.read(2) == Data([5, 0]))
        try socket.write(request + payload)
        try socket.finishWriting()
        try expect(try socket.read(10) == SOCKS.reply(0))
        try expect(try socket.read(payload.count + 1) == payload + Data([42]))
        try expect(try socket.readSome(1).isEmpty)
    }

    let latency = try await probe(service, address: address, credentials: credentials)
    try expect(latency >= 0)

    do {
        _ = try await probe(service, address: address,
                            credentials: ProxyCredentials(username: "user", password: "wrong"))
        throw TestFailure("A rejected password must fail the probe")
    } catch ProxyError.authentication {
    }
    try await fixture

    let counted = service.drainTraffic()
    try expect(Set(counted.keys) == Set([first, second]))
    for id in [first, second] {
        guard let totals = counted[id]?.values.first else { throw TestFailure("Traffic is missing for a relay") }
        try expect(totals.outgoing == UInt64(payload.count))
        try expect(totals.incoming == UInt64(payload.count + 1))
    }
    try expect(service.drainTraffic().isEmpty)
}

private func start(_ service: RelayService, id: UUID, address: ProxyAddress, credentials: ProxyCredentials) async throws -> UInt16 {
    let candidate = try Socket.listen()
    let port = try {
        defer { candidate.close() }
        return try candidate.boundPort()
    }()
    return try await withCheckedThrowingContinuation { continuation in
        service.start(id: id, port: port, address: address, credentials: credentials) { state in
            switch state {
            case .listening: continuation.resume(returning: port)
            case .failed(let error): continuation.resume(throwing: error)
            case .starting: break
            }
        }
    }
}

private func probe(_ service: RelayService, address: ProxyAddress, credentials: ProxyCredentials) async throws -> Int {
    try await withCheckedThrowingContinuation { continuation in
        service.probe(id: UUID(), address: address, credentials: credentials) { continuation.resume(with: $0) }
    }
}

private func serve(_ server: Socket, requests: [Data], secret: ProxyCredentials, payload: Data) async throws {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async {
            continuation.resume(with: Result {
                let expectedAuth = Data([1, UInt8(secret.username.utf8.count)] + secret.username.utf8
                                        + [UInt8(secret.password.utf8.count)] + secret.password.utf8)
                for request in requests {
                    let peer = try server.accept()
                    defer { peer.close() }
                    try choosePassword(on: peer)
                    guard try peer.read(expectedAuth.count) == expectedAuth else { throw SocketError.protocolMismatch }
                    try peer.write(Data([1, 0]))
                    guard try peer.read(request.count) == request else { throw SocketError.protocolMismatch }
                    let response = SOCKS.reply(0)
                    try peer.write(Data(response.prefix(1)))
                    try peer.write(Data(response.dropFirst()))
                    guard try peer.read(payload.count) == payload, try peer.readSome(1).isEmpty else {
                        throw SocketError.protocolMismatch
                    }
                    try peer.write(payload + Data([42]))
                    try peer.finishWriting()
                }
                let good = try server.accept()
                defer { good.close() }
                try choosePassword(on: good)
                guard try good.read(expectedAuth.count) == expectedAuth else { throw SocketError.protocolMismatch }
                try good.write(Data([1, 0]))
                let target = Data([5, 1, 0, 3, 11] + "example.com".utf8 + [0, 80])
                guard try good.read(target.count) == target else { throw SocketError.protocolMismatch }
                try good.write(SOCKS.reply(0))
                let head = Data("HEAD / HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n".utf8)
                guard try good.read(head.count) == head else { throw SocketError.protocolMismatch }
                try good.write(Data("HTTP/1.1 204 No Content\r\n\r\n".utf8))

                let bad = try server.accept()
                defer { bad.close() }
                try choosePassword(on: bad)
                let invalidAuth = Data([1, 4] + "user".utf8 + [5] + "wrong".utf8)
                guard try bad.read(invalidAuth.count) == invalidAuth else { throw SocketError.protocolMismatch }
                try bad.write(Data([1, 1]))
            })
        }
    }
}

private func choosePassword(on peer: Socket) throws {
    guard try peer.read(3) == Data([5, 1, 2]) else { throw SocketError.protocolMismatch }
    try peer.write(Data([5, 2]))
}

private enum SocketError: Error {
    case system(Int32), unexpectedEOF(Int, Int), protocolMismatch
}

private final class Socket: @unchecked Sendable {
    private let descriptor: Int32

    private init(_ descriptor: Int32) throws {
        guard descriptor >= 0 else { throw SocketError.system(errno) }
        self.descriptor = descriptor
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    }

    static func listen() throws -> Socket {
        let socket = try Socket(Darwin.socket(AF_INET, SOCK_STREAM, 0))
        do {
            try withLoopback(port: 0) { address, length in
                guard Darwin.bind(socket.descriptor, address, length) == 0,
                      Darwin.listen(socket.descriptor, 8) == 0 else { throw SocketError.system(errno) }
            }
            return socket
        } catch {
            socket.close()
            throw error
        }
    }

    static func connect(_ port: UInt16) throws -> Socket {
        let socket = try Socket(Darwin.socket(AF_INET, SOCK_STREAM, 0))
        do {
            try withLoopback(port: port) { address, length in
                guard Darwin.connect(socket.descriptor, address, length) == 0 else { throw SocketError.system(errno) }
            }
            return socket
        } catch {
            socket.close()
            throw error
        }
    }

    private static func withLoopback(
        port: UInt16, _ action: (UnsafePointer<sockaddr>, socklen_t) throws -> Void
    ) throws {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        try withUnsafePointer(to: &address) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { pointer in
                try action(pointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    func boundPort() throws -> UInt16 {
        var address = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
        }
        guard result == 0 else { throw SocketError.system(errno) }
        return UInt16(bigEndian: address.sin_port)
    }

    func accept() throws -> Socket {
        var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&ready, 1, 5_000) > 0 else { throw SocketError.system(ETIMEDOUT) }
        return try Socket(Darwin.accept(descriptor, nil, nil))
    }

    func readSome(_ count: Int) throws -> Data {
        var data = Data(count: count)
        let length = data.withUnsafeMutableBytes { Darwin.recv(descriptor, $0.baseAddress, count, 0) }
        guard length >= 0 else { throw SocketError.system(errno) }
        data.count = length
        return data
    }

    func read(_ count: Int) throws -> Data {
        var result = Data()
        while result.count < count {
            let next = try readSome(count - result.count)
            guard !next.isEmpty else { throw SocketError.unexpectedEOF(count, result.count) }
            result.append(next)
        }
        return result
    }

    func write(_ data: Data) throws {
        try data.withUnsafeBytes { buffer in
            var written = 0
            while written < buffer.count {
                let count = Darwin.send(descriptor, buffer.baseAddress?.advanced(by: written), buffer.count - written, 0)
                guard count > 0 else { throw SocketError.system(errno) }
                written += count
            }
        }
    }

    func finishWriting() throws {
        guard shutdown(descriptor, SHUT_WR) == 0 else { throw SocketError.system(errno) }
    }

    func close() {
        Darwin.close(descriptor)
    }
}
