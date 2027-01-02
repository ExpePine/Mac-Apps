import Foundation

enum SerperClient {
    /// Two searches for each company.
    static func people(at company: String, key: String) async throws -> [Contact] {
        var found: [[Contact]] = []
        for query in PeopleFinder.queries(company: company) {
            var request = URLRequest(url: PeopleFinder.endpoint, timeoutInterval: 30)
            request.httpMethod = "POST"
            request.setValue(key, forHTTPHeaderField: "X-API-KEY")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try PeopleFinder.body(query)
            let (data, response) = try await URLSession.shared.data(for: request)
            found.append(try PeopleFinder.contacts(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data, company: company))
        }
        return PeopleFinder.merge(found)
    }
}
