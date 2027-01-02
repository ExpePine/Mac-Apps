import Foundation

/// Someone at a job's company, found in Google results. Not checked against LinkedIn itself.
public struct Contact: Codable, Equatable, Identifiable, Sendable {
    public enum Group: String, Codable, CaseIterable, Sendable {
        case hr, senior
        public var label: String { self == .hr ? "HR and recruiters" : "Senior people" }
    }
    public var name: String
    public var headline: String
    public var url: String
    public var group: Group
    public var id: String { url }
}

public enum SearchError: LocalizedError, Equatable {
    case badKey, busy, failed(String)
    public var errorDescription: String? {
        switch self {
        case .badKey: return "Serper didn't accept the key. Check it in LinkLog > Settings."
        case .busy: return "Serper is busy. Try again later."
        case .failed(let why): return "Serper couldn't search: \(why)"
        }
    }
}

/// Finds LinkedIn profile links through Serper, a Google results service. LinkedIn itself is never contacted.
public enum PeopleFinder {
    public static let endpoint = URL(string: "https://google.serper.dev/search")!

    /// The name people use, without "Pvt Ltd" and similar.
    public static func shortName(_ company: String) -> String {
        var words = company.replacingOccurrences(of: #"\([^)]*\)|["“”]"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).map(String.init)
        let endings: Set = ["private", "pvt", "limited", "ltd", "llp", "llc", "inc", "india"]
        while words.count > 1, let last = words.last,
              endings.contains(last.lowercased().trimmingCharacters(in: .punctuationCharacters)) { words.removeLast() }
        return words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ,."))
    }

    /// One search for HR and one for senior people. Empty when the employer isn't named.
    public static func queries(company: String) -> [String] {
        let name = shortName(company)
        guard name.count > 1, name.range(of: "confidential", options: .caseInsensitive) == nil else { return [] }
        return [#"("Talent Acquisition" OR "Recruiter" OR "HR" OR "Human Resources")"#,
                #"("Founder" OR "CEO" OR "VP" OR "Director" OR "Head of")"#]
            .map { #"site:linkedin.com/in "\#(name)" "# + $0 }
    }

    public static func body(_ query: String) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["q": query, "num": 10, "gl": "in"] as [String: Any])
    }

    public static func contacts(status: Int, data: Data, company: String) throws -> [Contact] {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        switch status {
        case 200: break
        case 401, 403: throw SearchError.badKey
        case 429: throw SearchError.busy
        default: throw SearchError.failed(json?["message"] as? String ?? "error \(status)")
        }
        guard let json else { throw SearchError.failed("the answer wasn't readable") }
        let hits = json["organic"] as? [[String: Any]] ?? []
        return hits.compactMap { contact($0, company: company) }
    }

    public static func merge(_ lists: [[Contact]]) -> [Contact] {
        var seen = Set<String>()
        return lists.joined().filter { seen.insert($0.url.lowercased()).inserted }
    }

    static func contact(_ hit: [String: Any], company: String) -> Contact? {
        guard let link = (hit["link"] as? String).flatMap(URLComponents.init(string:)), let host = link.host?.lowercased(),
              host == "linkedin.com" || host.hasSuffix(".linkedin.com") else { return nil }
        let path = link.percentEncodedPath.split(separator: "/")
        guard path.count >= 2, path[0] == "in" else { return nil }

        let title = (hit["title"] as? String ?? "")
            .replacingOccurrences(of: #"\s*[|–-]\s*LinkedIn.*$"#, with: "", options: .regularExpression)
        let snippet = hit["snippet"] as? String ?? ""
        // Google also returns pages that don't name the company, so drop those.
        guard plain(title + " " + snippet).contains(plain(shortName(company))) else { return nil }

        let parts = title.replacingOccurrences(of: #"\s+[-–—|]\s+"#, with: "\n", options: .regularExpression)
            .components(separatedBy: "\n")
        let headline = parts.dropFirst().joined(separator: ", ")
        guard let name = parts.first, (3...60).contains(name.count), let group = group(headline) ?? group(snippet) else { return nil }
        return Contact(name: name, headline: headline, url: "https://www.linkedin.com/in/\(path[1])", group: group)
    }

    static func group(_ text: String) -> Contact.Group? {
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if has(#"recruit|talent|\b(hr|hrbp|chro)\b|human resources|people (partner|operations|ops)"#) { return .hr }
        if has(#"\b(ceo|cto|coo|cfo|cpo|cmo|founder|co-?founder|president|vp|avp|svp|chief|director|head|general manager)\b"#) { return .senior }
        return nil
    }

    /// Letters and digits only, with a space at each end so "Acme" doesn't match "Acmeville".
    private static func plain(_ text: String) -> String {
        " " + text.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
    }
}
