import Foundation
import Network

typealias Completion<Value> = (Result<Value, Error>) -> Void

extension NWConnection {
    func readExactly(_ count: Int, completion: @escaping Completion<Data>) {
        receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
            if let data, data.count == count {
                completion(.success(data))
            } else {
                completion(.failure(error.map { $0 as Error } ?? ProxyError.disconnected))
            }
        }
    }

    func write(_ bytes: Data, completion: @escaping Completion<Void>) {
        send(content: bytes, completion: .contentProcessed { error in
            if let error { completion(.failure(error)) }
            else { completion(.success(())) }
        })
    }

    func exchange(_ bytes: Data, expecting count: Int, completion: @escaping Completion<Data>) {
        write(bytes) { result in
            switch result {
            case .success: self.readExactly(count, completion: completion)
            case .failure(let error): completion(.failure(error))
            }
        }
    }
}

enum SOCKS {
    static func reply(_ code: UInt8) -> Data {
        Data([5, code, 0, 1, 0, 0, 0, 0, 0, 0])
    }

    static func readFrame(from connection: NWConnection, completion: @escaping Completion<Data>) {
        connection.readExactly(4) { result in
            switch result {
            case .failure(let error): completion(.failure(error))
            case .success(let header):
                func readAddress(prefix: Data, addressBytes: Int) {
                    connection.readExactly(addressBytes + 2) { tail in
                        completion(tail.map { header + prefix + $0 })
                    }
                }

                switch header[3] {
                case 1: readAddress(prefix: Data(), addressBytes: 4)
                case 4: readAddress(prefix: Data(), addressBytes: 16)
                case 3:
                    connection.readExactly(1) { length in
                        switch length {
                        case .success(let value) where value[0] > 0:
                            readAddress(prefix: value, addressBytes: Int(value[0]))
                        case .success: completion(.failure(ProxyError.invalidReply))
                        case .failure(let error): completion(.failure(error))
                        }
                    }
                default: completion(.failure(ProxyError.denied(8)))
                }
            }
        }
    }

    static func connect(
        via upstream: NWConnection,
        credentials: ProxyCredentials,
        request: Data,
        completion: @escaping Completion<Data>
    ) {
        upstream.exchange(Data([5, 1, 2]), expecting: 2) { method in
            switch method {
            case .failure(let error): completion(.failure(error))
            case .success(let bytes):
                guard bytes == Data([5, 2]) else {
                    completion(.failure(ProxyError.authentication))
                    return
                }
                authenticate(via: upstream, credentials: credentials) { result in
                    switch result {
                    case .failure(let error): completion(.failure(error))
                    case .success:
                        upstream.write(request) { sent in
                            switch sent {
                            case .failure(let error): completion(.failure(error))
                            case .success:
                                readFrame(from: upstream) { response in
                                    completion(response.flatMap { frame in
                                        guard frame[0] == 5, frame[2] == 0 else {
                                            return .failure(ProxyError.invalidReply)
                                        }
                                        return .success(frame)
                                    })
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private static func authenticate(
        via connection: NWConnection,
        credentials: ProxyCredentials,
        completion: @escaping Completion<Void>
    ) {
        let user = credentials.username.utf8
        let password = credentials.password.utf8
        var request = Data([1, UInt8(user.count)])
        request.append(contentsOf: user)
        request.append(UInt8(password.count))
        request.append(contentsOf: password)
        connection.exchange(request, expecting: 2) { result in
            completion(result.flatMap { response in
                response == Data([1, 0]) ? .success(()) : .failure(ProxyError.authentication)
            })
        }
    }
}
