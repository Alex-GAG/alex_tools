import Foundation
import RelayCore
import Security

enum LegacyProxyCredentials {
    static func read(_ ids: [UUID]) -> [UUID: ProxyCredentials] {
        guard !ids.isEmpty else { return [:] }
        // Older builds used the macOS file-based keychain. Suppress its ACL and unlock prompts
        // during this one-time import so the user can re-enter an inaccessible password in AlexTools.
        var interactionAllowed = DarwinBoolean(true)
        guard SecKeychainGetUserInteractionAllowed(&interactionAllowed) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { return [:] }
        defer { SecKeychainSetUserInteractionAllowed(interactionAllowed.boolValue) }

        var records: [UUID: ProxyCredentials] = [:]
        for id in Set(ids) {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "com.alextools.menu.socks5",
                kSecAttrAccount as String: id.uuidString,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var found: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess,
                  let data = found as? Data,
                  let credentials = try? JSONDecoder().decode(ProxyCredentials.self, from: data) else { continue }
            records[id] = credentials
        }
        return records
    }
}
