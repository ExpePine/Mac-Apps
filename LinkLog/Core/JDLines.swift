import Foundation

/// One line the user picked from a job description, to build a resume against.
public struct JDLine: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var text: String
    public var jobTitle: String
    public var company: String
    public var url: String
    public var addedAt: Date
}

/// Lines pasted into the extension's popup, waiting for the app.
public struct PendingLines: Codable, Equatable, Sendable {
    public var id: UUID
    public var addedAt: Date
    public var url: String
    public var pageTitle: String
    public var lines: [String]
}

/// All the lines from one job, newest job first.
public struct JDLineGroup: Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var url: String
    public var lines: [JDLine]

    /// Ready to paste beside a resume.
    public var copyText: String { title + "\n" + lines.map { "- " + $0.text }.joined(separator: "\n") }
}

public enum JDLines {
    public static let maxCharacters = 50_000

    /// One item per pasted line, without bullet marks, blanks or repeats.
    public static func split(_ pasted: String) -> [String] {
        var seen = Set<String>()
        return pasted.components(separatedBy: .newlines).map {
            $0.replacingOccurrences(of: #"^[\s•●○▪■◦·*‣–—-]+"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// Identifies a job page. Tracking details are ignored, but LinkedIn keeps its job number after the "?".
    public static func page(_ url: String) -> String {
        guard let parts = URLComponents(string: url), let host = parts.host else { return "" }
        let job = parts.queryItems?.first { $0.name == "currentJobId" }?.value
        return host + parts.path + (job.map { "?" + $0 } ?? "")
    }

    public static func groups(_ lines: [JDLine], matching query: String = "") -> [JDLineGroup] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        var groups: [JDLineGroup] = []
        for line in lines {
            let title = [line.jobTitle, line.company].filter { !$0.isEmpty }.joined(separator: ", ")
            let haystack = (title + "\n" + line.text).lowercased()
            guard words.allSatisfy({ haystack.contains($0) }) else { continue }
            let page = page(line.url)
            let id = page.isEmpty ? title : page
            if let i = groups.firstIndex(where: { $0.id == id }) {
                groups[i].lines.append(line)
            } else {
                groups.append(JDLineGroup(id: id, title: title.isEmpty ? "No job page" : title, url: line.url, lines: [line]))
            }
        }
        func newest(_ group: JDLineGroup) -> Date { group.lines.map(\.addedAt).max() ?? .distantPast }
        return groups.sorted { newest($0) > newest($1) }
    }
}
