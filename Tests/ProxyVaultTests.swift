import Foundation
import RelayCore

@main
struct ProxyVaultTests {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "AlexTools-vault-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = ProxyVault(directory: root)
        try expect(try vault.load(importLegacy: unexpectedImport).isEmpty)
        let directory = root.appending(path: "ProxyVault")
        let database = directory.appending(path: "proxies.aesgcm")
        let key = directory.appending(path: "key")
        try expect(!FileManager.default.fileExists(atPath: key.path))

        let credentialID = UUID()
        let credentials = try ProxyCredentials(username: "fixture-username", password: "fixture-password")
        let profile = ProxyProfile(id: UUID(), address: try ProxyAddress(host: "stored-proxy.example", port: 1891),
                                   localPort: 2081, enabled: true)
        let record = ProxyRecord(profile: profile, credentials: credentials)
        try vault.save([record], replacing: [])
        try expect(try vault.load(importLegacy: unexpectedImport) == [record])
        for url in [key, database] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            try expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        }
        let directoryAttributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        try expect((directoryAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        let original = try Data(contentsOf: database)
        for text in [credentials.username, credentials.password, profile.address.host, profile.id.uuidString] {
            try expect(original.range(of: Data(text.utf8)) == nil)
        }

        var changed = record
        changed.profile.localPort = 2082
        try vault.save([changed], replacing: [record])
        try rejects { try vault.save([], replacing: [record]) }
        try expect(try vault.load(importLegacy: unexpectedImport) == [changed])

        let intact = try Data(contentsOf: database)
        var altered = intact
        altered[altered.startIndex + 15] ^= 1
        try altered.write(to: database)
        try rejects { _ = try vault.load(importLegacy: unexpectedImport) }
        try rejects { try vault.save([record], replacing: [changed]) }
        try expect(try Data(contentsOf: database) == altered)
        try intact.write(to: database)

        let keyData = try Data(contentsOf: key)
        try FileManager.default.removeItem(at: key)
        try rejects { _ = try vault.load(importLegacy: unexpectedImport) }
        try rejects { try vault.save([], replacing: [changed]) }
        try expect(!FileManager.default.fileExists(atPath: key.path))
        try keyData.write(to: key)
        try expect(try vault.load(importLegacy: unexpectedImport) == [changed])

        let legacy = root.appending(path: "Legacy")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let legacyFile = legacy.appending(path: "proxies.json")
        let missingID = UUID()
        let second = ProxyProfile(id: UUID(), address: profile.address, localPort: 2083, enabled: false)
        let legacyPayload = try [legacyJSON(profile, credentialID), legacyJSON(second, missingID)]
        try JSONSerialization.data(withJSONObject: legacyPayload).write(to: legacyFile)
        let migrated = ProxyVault(directory: legacy)
        let loaded = try migrated.load { ids in
            precondition(ids == [credentialID, missingID])
            return [credentialID: credentials]
        }
        try expect(loaded == [record, ProxyRecord(profile: second, credentials: nil)])
        try expect(!FileManager.default.fileExists(atPath: legacyFile.path))
        try expect(try migrated.load(importLegacy: unexpectedImport) == loaded)
        let writtenByOldVersion = try JSONSerialization.data(withJSONObject: [legacyJSON(second, missingID)])
        try writtenByOldVersion.write(to: legacyFile)
        try expect(try migrated.load(importLegacy: unexpectedImport) == loaded)
        try expect(try Data(contentsOf: legacyFile) == writtenByOldVersion)
        print("PASS vault encryption, permissions, tamper and missing-key detection, stale-write rejection, and legacy import")
    }

    private static func legacyJSON(_ profile: ProxyProfile, _ credentialID: UUID) throws -> [String: Any] {
        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as! [String: Any]
        object["credentialID"] = credentialID.uuidString
        return object
    }

    private static func unexpectedImport(_ ids: [UUID]) -> [UUID: ProxyCredentials] {
        fatalError("An encrypted store must never read legacy credentials")
    }

    private struct Failure: Error { let line: UInt }
    private static func expect(_ condition: @autoclosure () throws -> Bool, line: UInt = #line) throws {
        guard try condition() else { throw Failure(line: line) }
    }

    private static func rejects(_ operation: () throws -> Void, line: UInt = #line) throws {
        do { try operation() }
        catch { return }
        throw Failure(line: line)
    }
}
