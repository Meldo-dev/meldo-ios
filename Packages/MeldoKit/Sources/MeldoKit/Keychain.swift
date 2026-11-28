import Foundation
import Security

/// Minimal Keychain wrapper for the Google Drive and Teams tokens and the Drive key. Stored only on this
/// device (not in backups or iCloud Keychain) and readable after first unlock.
public nonisolated enum Keychain: Sendable {
    private static let service = "app.meldeplanner.webuntis"

    /// Replaces the secret in place, so a failed write never loses the old one.
    public static func save(_ secret: String, account: String) -> Bool {
        let match: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let values: [String: Any] = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: Data(secret.utf8),
        ]
        let status = SecItemUpdate(match as CFDictionary, values as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(match.merging(values) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    /// Removes every Meldo secret on this device.
    public static func deleteAll() {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        SecItemDelete(query as CFDictionary)
    }

    /// Removes the WebUntis login. Its account names look like "server|school|user"; no other account contains a "|".
    public static func deleteUntisSecrets() {
        untisAccounts().forEach { delete(account: $0) }
    }

    public static var hasUntisSecrets: Bool { !untisAccounts().isEmpty }

    private static func untisAccounts() -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let list = items as? [[String: Any]] else { return [] }
        return list.compactMap { $0[kSecAttrAccount as String] as? String }.filter { $0.contains("|") }
    }

    /// Keychain items outlive the app. A fresh install (nothing connected, never run
    /// before) starts without the secrets an earlier install left behind; `alwaysForget`
    /// accounts (Google Drive) go even when the restored data still has a connection.
    public static func forgetEarlierInstall(hasConnection: Bool, alwaysForget: [String] = [], defaults: UserDefaults = .standard) {
        let marker = "keychain.installed"
        guard !defaults.bool(forKey: marker) else { return }
        if !hasConnection { deleteAll() } else { alwaysForget.forEach { delete(account: $0) } }
        defaults.set(true, forKey: marker)
    }

    public static func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public static func delete(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
