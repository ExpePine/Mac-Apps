import Foundation
import Security

/// Keeps the Groq key in the Mac's Keychain.
enum Keychain {
    private static let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                              kSecAttrService as String: "com.rajmishra.LinkLog",
                                              kSecAttrAccount as String: "groq-api-key"]

    static func load() -> String? {
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// An empty key removes the saved one.
    static func save(_ key: String) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let removed = SecItemDelete(item as CFDictionary)
        guard removed == errSecSuccess || removed == errSecItemNotFound else { throw failure(removed) }
        guard !key.isEmpty else { return }
        var new = item
        new[kSecValueData as String] = Data(key.utf8)
        let added = SecItemAdd(new as CFDictionary, nil)
        guard added == errSecSuccess else { throw failure(added) }
    }

    private static func failure(_ status: OSStatus) -> NSError {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
        return NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: text])
    }
}
