import Foundation
import Security

/// Web search through a service you have a key for. It asks for Google results and never opens LinkedIn.
enum Search {
    enum Service: String, CaseIterable { case serper, serpapi }
    struct Problem: LocalizedError { let errorDescription: String? }

    /// The service you saved a key for.
    static var current: Service? { Service.allCases.first { Keychain.read($0.rawValue) != nil } }

    /// Runs the searches and returns each result's title, address and snippet.
    static func run(_ queries: [String]) async throws -> [[String: String]] {
        guard let service = current, let key = Keychain.read(service.rawValue) else { throw Problem(errorDescription: "Add a search key in Settings first.") }
        var out: [[String: String]] = []
        for query in queries.prefix(3) {
            var (data, response) = try await URLSession.shared.data(for: request(service, key, query))
            if (response as? HTTPURLResponse)?.statusCode == 400, String(decoding: data, as: UTF8.self).localizedCaseInsensitiveContains("pattern") {
                // Some free plans may refuse "site:". The same words without it still bring up profiles.
                (data, response) = try await URLSession.shared.data(for: request(service, key, query.replacingOccurrences(of: "site:", with: "")))
            }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if code == 401 || code == 403 { throw Problem(errorDescription: "The search service didn’t accept your key.") }
            if code == 429 || code == 402 { throw Problem(errorDescription: "You’ve used up your searches with this service for now.") }
            guard (200..<300).contains(code), let json else {
                throw Problem(errorDescription: (json?["message"] ?? json?["error"]) as? String ?? "The search service didn’t answer (\(code)).")
            }
            let results = json[service == .serper ? "organic" : "organic_results"] as? [[String: Any]] ?? []
            out += results.map { ["title": $0["title"] as? String ?? "", "url": $0["link"] as? String ?? "", "snippet": $0["snippet"] as? String ?? ""] }
        }
        return out
    }

    private static func request(_ service: Service, _ key: String, _ query: String) throws -> URLRequest {
        switch service {
        case .serper:
            var request = URLRequest(url: URL(string: "https://google.serper.dev/search")!, timeoutInterval: 30)
            request.httpMethod = "POST"
            request.setValue(key, forHTTPHeaderField: "X-API-KEY")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["q": query, "gl": "in"])
            return request
        case .serpapi:
            var parts = URLComponents(string: "https://serpapi.com/search.json")!
            parts.queryItems = [("engine", "google"), ("q", query), ("gl", "in"), ("api_key", key)].map { URLQueryItem(name: $0.0, value: $0.1) }
            return URLRequest(url: parts.url!, timeoutInterval: 30)
        }
    }
}

enum Keychain {
    private static func item(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.raj.JobTrail.search", kSecAttrAccount as String: account]
    }

    static func read(_ account: String) -> String? {
        var found: CFTypeRef?
        let query = item(account).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// An empty value removes the key.
    static func write(_ account: String, _ value: String) throws {
        SecItemDelete(item(account) as CFDictionary)
        guard !value.isEmpty else { return }
        let status = SecItemAdd(item(account).merging([kSecValueData as String: Data(value.utf8)]) { $1 } as CFDictionary, nil)
        guard status == errSecSuccess else { throw Search.Problem(errorDescription: "The key couldn’t be saved in Keychain (\(status)).") }
    }
}
