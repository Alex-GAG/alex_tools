import Foundation
import RelayCore

struct ProxyProfile: Identifiable, Codable, Equatable {
    let id: UUID
    var address: ProxyAddress
    var localPort: UInt16
    var enabled: Bool

    var localAddress: String { "127.0.0.1:\(localPort)" }
}

struct ProxyRecord: Identifiable, Codable, Equatable {
    var profile: ProxyProfile
    var credentials: ProxyCredentials?

    var id: UUID { profile.id }
}

struct AppFiles {
    let directory = URL.applicationSupportDirectory.appending(path: "AlexTools", directoryHint: .isDirectory)

    func read<T: Decodable>(_ type: T.Type, from name: String, default fallback: T) throws -> T {
        let url = directory.appending(path: name)
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return fallback
        }
    }

    func write<T: Encodable>(_ value: T, to name: String) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let data = try JSONEncoder().encode(value)
        try data.write(to: directory.appending(path: name), options: .atomic)
    }
}
