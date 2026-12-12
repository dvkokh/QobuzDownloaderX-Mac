import Foundation
import QobuzCore
import Security

enum KeychainStore {
    static let service = "io.github.ImAiiR.QobuzDownloaderX.macOS"
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: "session"]
    }
    static func read() throws -> Credentials? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw failure(status) }
        return try JSONDecoder().decode(Credentials.self, from: data)
    }
    static func save(_ credentials: Credentials) throws {
        var profiles = try accounts()
        profiles.removeAll { $0.userID == credentials.userID }
        profiles.append(credentials)
        try write(JSONEncoder().encode(profiles), account: "accounts")
        let data = try JSONEncoder().encode(credentials)
        try write(data, account: "session")
    }
    static func accounts() throws -> [Credentials] {
        var request = query
        request[kSecAttrAccount as String] = "accounts"
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data else { throw failure(status) }
        return try JSONDecoder().decode([Credentials].self, from: data)
    }
    static func forget(_ userID: String) throws {
        try write(JSONEncoder().encode(accounts().filter { $0.userID != userID }), account: "accounts")
        if try read()?.userID == userID { try delete() }
    }
    private static func write(_ data: Data, account: String) throws {
        var query = query
        query[kSecAttrAccount as String] = account
        let values: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw failure(status) }
    }
    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }
    static func failure(_ status: OSStatus) -> QobuzError {
        .message("Не удалось обратиться к Связке ключей macOS (\(status)).")
    }
}
