import Foundation
import Security

struct SimpleOneSessionKeychain {
    private(set) static var generation = UUID()
    private static let service = "LumaWork.SimpleOne"
    private static let account = "auth"

    static func readAuthKey() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else {
            return nil
        }
        return value
    }

    static func saveAuthKey(_ authKey: String) throws {
        let data = Data(authKey.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data
        ]

        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess {
            SimpleOneProtectedAccess.clearArchiveOwner()
            generation = UUID()
            NotificationCenter.default.post(name: .simpleOneSessionChanged, object: nil)
            return
        }
        if status != errSecItemNotFound {
            throw SimpleOneServiceError.server("Не удалось обновить сессию SimpleOne.")
        }

        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw SimpleOneServiceError.server("Не удалось сохранить сессию SimpleOne.")
        }
        SimpleOneProtectedAccess.clearArchiveOwner()
        generation = UUID()
        NotificationCenter.default.post(name: .simpleOneSessionChanged, object: nil)
    }

    static func deleteAuthKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
        SimpleOneProtectedAccess.clearArchiveOwner()
        generation = UUID()
        NotificationCenter.default.post(name: .simpleOneSessionChanged, object: nil)
    }
}
