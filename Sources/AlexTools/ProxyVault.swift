import CryptoKit
import Darwin
import Foundation
import RelayCore

struct ProxyVault {
    private let directory: URL
    private let legacy: URL
    private var database: URL { directory.appending(path: "proxies.aesgcm") }
    private var keyFile: URL { directory.appending(path: "key") }

    init(directory: URL) {
        legacy = directory.appending(path: "proxies.json")
        self.directory = directory.appending(path: "ProxyVault", directoryHint: .isDirectory)
    }

    func load(importLegacy: ([UUID]) -> [UUID: ProxyCredentials] = LegacyProxyCredentials.read) throws -> [ProxyRecord] {
        try exclusively {
            if let records = try readDatabase() {
                return records
            }
            guard let data = try readIfPresent(legacy) else { return [] }
            let profiles = try JSONDecoder().decode([LegacyProfile].self, from: data)
            let credentials = importLegacy(profiles.map(\.credentialID))
            let records = profiles.map { ProxyRecord(profile: $0.profile, credentials: credentials[$0.credentialID]) }
            try writeDatabase(records, allowNewKey: true)
            // Remove only the file we just imported. A previous app version may still be running.
            if (try? readIfPresent(legacy)) == data {
                try? FileManager.default.removeItem(at: legacy)
            }
            return records
        }
    }

    func save(_ records: [ProxyRecord], replacing previous: [ProxyRecord]) throws {
        try exclusively {
            let current = try readDatabase()
            guard (current ?? []) == previous else { throw Failure.changed }
            try writeDatabase(records, allowNewKey: current == nil)
        }
    }

    private func readDatabase() throws -> [ProxyRecord]? {
        guard let encrypted = try readIfPresent(database) else { return nil }
        let key = try loadKey(allowCreation: false)
        do {
            let container = try AES.GCM.SealedBox(combined: encrypted)
            let plain = try AES.GCM.open(container, using: key)
            return try JSONDecoder().decode([ProxyRecord].self, from: plain)
        } catch {
            throw Failure.invalidDatabase
        }
    }

    private func writeDatabase(_ records: [ProxyRecord], allowNewKey: Bool) throws {
        let key = try loadKey(allowCreation: allowNewKey)
        let plain = try JSONEncoder().encode(records)
        guard let encrypted = try AES.GCM.seal(plain, using: key).combined else {
            throw Failure.invalidDatabase
        }
        try writePrivate(encrypted, to: database)
    }

    private func loadKey(allowCreation: Bool) throws -> SymmetricKey {
        if let data = try readIfPresent(keyFile) {
            guard data.count == 32 else { throw Failure.invalidKey }
            return SymmetricKey(data: data)
        }
        guard allowCreation else { throw Failure.invalidKey }
        let key = SymmetricKey(size: .bits256)
        try writePrivate(key.withUnsafeBytes { Data($0) }, to: keyFile)
        return key
    }

    private func readIfPresent(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func exclusively<T>(_ work: () throws -> T) throws -> T {
        let manager = FileManager.default
        let permissions: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: permissions)
        try manager.setAttributes(permissions, ofItemAtPath: directory.path)

        let lockFile = directory.appending(path: ".lock")
        let descriptor = open(lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        }
        return try work()
    }

    private func writePrivate(_ data: Data, to destination: URL) throws {
        // mkstemp starts at 0600. The rename publishes the complete file with its final permissions.
        var template = directory.appending(path: ".write.XXXXXX").path.utf8CString
        let descriptor = template.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }

        let temporary = template.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer {
            try? handle.close()
            unlink(temporary)
        }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard rename(temporary, destination.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    private struct LegacyProfile: Decodable {
        let profile: ProxyProfile
        let credentialID: UUID

        private enum CodingKeys: String, CodingKey { case credentialID }

        init(from decoder: Decoder) throws {
            profile = try ProxyProfile(from: decoder)
            credentialID = try decoder.container(keyedBy: CodingKeys.self).decode(UUID.self, forKey: .credentialID)
        }
    }

    private enum Failure: LocalizedError {
        case changed, invalidDatabase, invalidKey

        var errorDescription: String? {
            switch self {
            case .changed: return "Прокси изменены в другом экземпляре AlexTools. Перезапустите приложение."
            case .invalidDatabase: return "Не удалось расшифровать или проверить целостность файла прокси."
            case .invalidKey: return "Ключ локального хранилища прокси отсутствует или повреждён."
            }
        }
    }
}
