import Foundation
import Security

/// Keeps the user's keys in the Mac's Keychain.
enum Keychain {
    enum Account: String { case groq = "groq-api-key", serper = "serper-api-key" }

    private static func item(_ account: Account) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.rajmishra.LinkLog",
         kSecAttrAccount as String: account.rawValue]
    }

    static func load(_ account: Account = .groq) -> String? {
        var query = item(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// An empty key removes the saved one.
    static func save(_ key: String, _ account: Account = .groq) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let removed = SecItemDelete(item(account) as CFDictionary)
        guard removed == errSecSuccess || removed == errSecItemNotFound else { throw failure(removed) }
        guard !key.isEmpty else { return }
        var new = item(account)
        new[kSecValueData as String] = Data(key.utf8)
        let added = SecItemAdd(new as CFDictionary, nil)
        guard added == errSecSuccess else { throw failure(added) }
    }

    private static func failure(_ status: OSStatus) -> NSError {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
        return NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: text])
    }
}
