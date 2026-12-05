import Foundation
import Security

/// Lightweight iOS Keychain helper for sensitive tokens (migrating plaintext UserDefaults secrets safely).
public enum KeychainStore {
    private static let service = "com.autofarm.gps.credentials"

    @discardableResult
    public static func saveString(_ value: String, account: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(baseQuery as CFDictionary)

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    public static func loadString(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    public static func delete(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Reads from Keychain first; if missing and a legacy UserDefaults string exists, migrates and deletes the plaintext key.
    public static func loadOrMigrateString(account: String, legacyUserDefaultsKey: String) -> String {
        if let existing = loadString(account: account), !existing.isEmpty {
            if UserDefaults.standard.string(forKey: legacyUserDefaultsKey) != nil {
                UserDefaults.standard.removeObject(forKey: legacyUserDefaultsKey)
            }
            return existing
        }
        if let legacy = UserDefaults.standard.string(forKey: legacyUserDefaultsKey), !legacy.isEmpty {
            _ = saveString(legacy, account: account)
            UserDefaults.standard.removeObject(forKey: legacyUserDefaultsKey)
            return legacy
        }
        return ""
    }
}
