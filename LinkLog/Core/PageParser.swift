import Foundation

/// Turns recognised text into people and posts.
/// This is best effort: it relies on LinkedIn's English layout, which can change.
/// The full text and the screenshot are always kept, so a miss loses nothing.
public enum PageParser {

    // MARK: Page type

    public static func isLinkedIn(_ string: String) -> Bool { isPage(string, on: "linkedin.com") }
    public static func isNaukri(_ string: String) -> Bool { isPage(string, on: "naukri.com") }

    private static func isPage(_ string: String, on site: String) -> Bool {
        guard let parts = URLComponents(string: string), parts.scheme == "https",
              let host = parts.host?.lowercased() else { return false }
        return host == site || host.hasSuffix("." + site)
    }

    public static func kind(forURL string: String) -> CaptureKind {
        let path = (URLComponents(string: string)?.path ?? "").lowercased()
        if path.hasPrefix("/in/") {
            return path.contains("/recent-activity") ? .post : .profile
        }
        if path.hasPrefix("/feed") || path.hasPrefix("/posts/") || path.hasPrefix("/pulse/") { return .post }
        if path.hasPrefix("/mynetwork") { return .connections }
        if path.hasPrefix("/messaging") { return .message }
        if path.hasPrefix("/notifications") { return .notification }
        if path.hasPrefix("/company/") || path.hasPrefix("/school/") { return .company }
        if path.hasPrefix("/jobs") { return .job }
        return .other
    }

    public static func cleanTitle(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: #"^\(\d+\+?\)\s*"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s*\|\s*LinkedIn\s*$"#, with: "", options: .regularExpression)
        return t == "LinkedIn" ? "" : t
    }

    public static func entries(kind: CaptureKind, pageTitle: String, lines: [TextLine]) -> [Entry] {
        let sorted = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            .sorted { $0.y < $1.y }
        switch kind {
        case .post: return posts(sorted)
        case .profile: return profile(sorted, title: cleanTitle(pageTitle))
        case .connections: return connections(sorted)
        case .company:
            let name = cleanTitle(pageTitle).components(separatedBy: ":").first ?? ""
            return name.isEmpty ? [] : [Entry(name: name.trimmingCharacters(in: .whitespaces))]
        default: return []
        }
    }

    // MARK: Posts

    /// Post headers carry an age such as "2d •" or "3w • Edited •".
    private static let agePattern = #"^(\d{1,2}(?:mo|yr|[smhdwy])|now)\s*(?:$|[•·.*–—-]|edited)"# // text recognition can turn the dot into a dash
    private static let degreePattern = #"[•·]\s*(1st|2nd|3rd\+?|Following|You)\b"#

    static func posts(_ lines: [TextLine]) -> [Entry] {
        let anchors = lines.indices.filter { matches(lines[$0].text, agePattern) }
        var found: [Entry] = []
        for (n, a) in anchors.enumerated() {
            let anchor = lines[a]
            // Keep to the anchor's own column, leaving out LinkedIn's side panels.
            let inColumn: (TextLine) -> Bool = { $0.x >= anchor.x - 0.08 && $0.x <= anchor.x + 0.33 }
            let previousY = n > 0 ? lines[anchors[n - 1]].y : -1

            // Header: up to four lines just above the age, no further than the last post's buttons.
            var header: [TextLine] = []
            for line in lines[..<a].reversed() where inColumn(line) {
                if line.y <= previousY || anchor.y - line.y > 0.12 || isActionBar(line.text) || header.count == 4 { break }
                header.insert(line, at: 0)
            }
            guard !header.isEmpty else { continue } // comment ages and stray numbers

            var entry = Entry(when: (capture(anchor.text, agePattern) ?? "").lowercased())
            let nameIndex = header.firstIndex { matches($0.text, degreePattern) } ?? 0
            entry.degree = capture(header[nameIndex].text, degreePattern) ?? ""
            entry.name = nameOnly(header[nameIndex].text)
            if entry.name.isEmpty, nameIndex > 0 { entry.name = nameOnly(header[nameIndex - 1].text) }
            entry.headline = header[(nameIndex + 1)...].map(\.text)
                .first { !matches($0, #"followers?$"#) } ?? ""

            // Body: below the age, until the counts or the Like / Comment row.
            let nextY = n + 1 < anchors.count ? lines[anchors[n + 1]].y : 2
            var body: [String] = []
            for line in lines[(a + 1)...] where inColumn(line) {
                if line.y >= nextY || isActionBar(line.text) { break }
                if readCounts(line.text, into: &entry) { continue }
                if matches(line.text, #"^(\+ ?)?follow$|^[.…]{0,3}\s*(see )?more$"#) { continue }
                body.append(line.text)
            }
            entry.detail = body.joined(separator: "\n")
            found.append(entry)
        }
        return found
    }

    private static func isActionBar(_ text: String) -> Bool {
        matches(text, #"^\W*(like|comment|repost|send)(\W+(comment|repost|send))*\W*$"#)
    }

    /// Reads "1,204", "48 comments • 6 reposts" and "Ana and 37 others".
    private static func readCounts(_ text: String, into entry: inout Entry) -> Bool {
        var hit = false
        if let c = capture(text, #"([\d.,]+K?)\s+comments?\b"#), let value = number(c),
           matches(text, #"^[\W\d.,Kk]*comments?\b"#) {
            entry.comments = value
            hit = true
        }
        if let r = capture(text, #"([\d.,]+K?)\s+reposts?\b"#), let value = number(r),
           matches(text, #"^([\d.,K]+\s+comments?)?\W*[\d.,K]+\s+reposts?\W*$"#) {
            entry.reposts = value
            hit = true
        }
        if !hit, let others = capture(text, #"\band ([\d.,]+K?) others?$"#), let value = number(others) {
            entry.reactions = value + 1
            hit = true
        }
        if !hit, matches(text, #"^[^\w]*[\d.,]+K?$"#), let digits = capture(text, #"([\d.,]+K?)$"#),
           let value = number(digits) {
            entry.reactions = value
            hit = true
        }
        return hit
    }

    // MARK: Profiles

    static func profile(_ lines: [TextLine], title: String) -> [Entry] {
        guard !title.isEmpty else { return [] }
        var entry = Entry(name: title)
        guard let at = lines.firstIndex(where: {
            nameOnly($0.text).caseInsensitiveCompare(title) == .orderedSame
        }) else { return [entry] }
        let nameLine = lines[at]
        let column = lines[at...].filter { abs($0.x - nameLine.x) < 0.25 && $0.y - nameLine.y < 0.35 }

        if column.contains(where: { matches($0.text, #"^\W*pending$"#) }) { entry.relation = .requested }
        entry.degree = column.prefix(4).compactMap { capture($0.text, degreePattern) }.first ?? ""
        for line in column.dropFirst() {
            let text = line.text
            if matches(text, degreePattern) && nameOnly(text).isEmpty { continue }
            if matches(text, #"contact info"#) {
                entry.detail = text.replacingOccurrences(of: #"\s*[•·]?\s*Contact info.*$"#, with: "",
                                                         options: [.regularExpression, .caseInsensitive])
                break
            }
            if matches(text, #"^(he/him|she/her|they/them)|followers|connections|^(message|connect|follow|more|pending)$"#) { continue }
            if entry.headline.isEmpty, abs(line.x - nameLine.x) < 0.03 { entry.headline = text }
        }
        return [entry]
    }

    // MARK: Connections list

    static func connections(_ lines: [TextLine]) -> [Entry] {
        let connected = #"^connected (?:on )?(.+)$"#
        let sent = #"^sent (today|yesterday|.+ ago)$"# // the sent invitations page
        var found: [Entry] = []
        var previousY = -1.0
        for (i, line) in lines.enumerated() {
            let accepted = capture(line.text, connected)
            guard let when = accepted ?? capture(line.text, sent) else { continue }
            let card = lines[..<i].filter {
                $0.y > previousY && line.y - $0.y < 0.12 && abs($0.x - line.x) < 0.04
            }
            previousY = line.y
            guard let first = card.first else { continue }
            var entry = Entry(name: nameOnly(first.text), headline: card.dropFirst().map(\.text).joined(separator: " "),
                              when: when, degree: accepted == nil ? "" : "1st")
            entry.relation = accepted == nil ? .requested : .connected
            found.append(entry)
        }
        return found
    }

    // MARK: Helpers

    static func nameOnly(_ text: String) -> String {
        var t = text.replacingOccurrences(of: #"\s*[•·].*$"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s*\((he|she|they)/\w+\)\s*$"#, with: "",
                                   options: [.regularExpression, .caseInsensitive])
        return t.trimmingCharacters(in: .whitespaces)
    }

    static func number(_ text: String) -> Int? {
        var t = text.uppercased()
        let thousands = t.hasSuffix("K")
        if thousands { t.removeLast() }
        t = t.replacingOccurrences(of: ",", with: "")
        if thousands { return Double(t).map { Int(($0 * 1000).rounded()) } }
        return Int(t)
    }

    static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// First capture group, if it matched.
    static func capture(_ text: String, _ pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }
}
