import Foundation

/// Where a connection stands, judged only from what a capture showed.
public enum Relation: String, Codable, CaseIterable, Identifiable, Sendable {
    case connected, requested, invitedYou = "invited_you", unknown

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .connected: return "Accepted"
        case .requested: return "Not accepted yet"
        case .invitedYou: return "Invited you"
        case .unknown: return "Not known"
        }
    }
}

/// The ways people can be grouped. Groq fills in all but the user's own label.
public enum Facet: String, CaseIterable, Identifiable, Sendable {
    case industry, title, reason, label

    public var id: String { rawValue }

    public var name: String {
        switch self {
        case .industry: return "Industry"
        case .title: return "Title"
        case .reason: return "Why connected"
        case .label: return "My label"
        }
    }

    public var defaults: [String] {
        switch self {
        case .industry:
            return ["Technology", "Finance", "Consulting", "Recruiting & Staffing", "Healthcare", "Education", "Manufacturing",
                    "Retail & E-commerce", "Media & Marketing", "Energy", "Telecom", "Government & Nonprofit", "Other"]
        case .title:
            return ["Founder or CEO", "Executive", "Director or Head", "Product", "Engineering", "Data & AI", "Design",
                    "Recruiter or HR", "Sales & Marketing", "Finance", "Operations", "Student", "Other"]
        case .reason:
            return ["Recruiter", "Hiring manager", "Client or prospect", "Peer", "Referral", "Mentor or adviser", "Other"]
        case .label: return ["Priority", "Follow up", "Keep in touch"]
        }
    }
}

/// Corrections made by hand, kept apart from what was read so that new captures never overwrite them.
public struct PersonEdit: Codable, Equatable, Sendable {
    /// Keyed by Facet. An empty value clears what was read.
    public var groups: [String: String] = [:]
    public var relation: Relation?
    public var relationSetAt: Date?
    public var messages: [String] = []
    // Optional, so corrections saved before these existed still open.
    public var messagedAt: Date?
    public var meetingAt: Date?
    public var met: Bool?
    public var followUpAt: Date?
    public var notes: [PersonNote]?
    public init() {}
}

/// One person, put together from every capture that shows them.
public struct Person: Identifiable, Equatable, Sendable {
    public struct Message: Equatable, Sendable {
        public var text: String
        public var capturedAt: Date?
    }
    public let id: String
    public var name: String
    public var headline = ""
    public var groups: [String: String] = [:]
    public var relation = Relation.unknown
    /// When a capture last showed where the connection stands.
    public var checkedAt: Date?
    public var messages: [Message] = []
    public var profile: String?
    /// True once a conversation, not just an invitation note, has been captured or added.
    public var messaged = false
    public var theyWroteLast = false
    public var lastContact: Date?
    public var meetingAt: Date?
    public var met = false
    public var followUpAt: Date?
    public var notes: [PersonNote] = []
    public var captureIDs: [UUID] = []

    public subscript(facet: Facet) -> String { groups[facet.rawValue] ?? "" }
    public var industry: String { self[.industry] }
    public var title: String { self[.title] }
    public var reason: String { self[.reason] }
    public var label: String { self[.label] }
    public var wrote: String { messages.map(\.text).joined(separator: "\n\n") }

    public var statusLabel: String {
        guard let checkedAt, relation != .unknown else { return relation.label }
        return "\(relation.label) (\(checkedAt.formatted(date: .abbreviated, time: .omitted)))"
    }

    public func matches(_ query: String) -> Bool {
        let text = ([name, headline, wrote] + groups.values).joined(separator: "\n").lowercased()
        return query.lowercased().split(whereSeparator: \.isWhitespace).allSatisfy { text.contains($0) }
    }
}

public enum People {
    /// Builds the list, oldest capture first, so the newest sighting decides the status.
    public static func build(from captures: [Capture], edits: [String: PersonEdit] = [:], myName: String = "") -> [Person] {
        var people: [Person] = []
        let me = key(myName)
        for capture in captures.sorted(by: { $0.capturedAt < $1.capturedAt }) {
            let slug = capture.kind == .profile ? profilePath(capture.url) : nil
            for entry in capture.entries {
                let name = key(entry.name)
                guard !name.isEmpty, name != me, entry.isPerson != false else { continue }
                let relation = entry.relation ?? (entry.degree.hasPrefix("1st") ? .connected : .unknown)
                let wrote = entry.myMessages ?? []

                let at: Int
                if let known = match(name, slug: slug, headline: entry.headline, in: people) {
                    at = known
                } else {
                    // Post authors and passing mentions don't belong in the list, unless already there.
                    guard [.connections, .profile, .message].contains(capture.kind)
                            || capture.kind != .post && (relation != .unknown || !wrote.isEmpty) else { continue }
                    let taken = people.contains { $0.id == name }
                    people.append(Person(id: taken ? "\(name)#\(slug ?? key(entry.headline))" : name, name: entry.name))
                    at = people.count - 1
                }
                people[at].captureIDs.append(capture.id)
                if !entry.headline.isEmpty { people[at].headline = entry.headline }
                for (facet, value) in entry.groups ?? [:] where !value.isEmpty { people[at].groups[facet] = value }
                if let slug { people[at].profile = slug }
                if relation != .unknown {
                    people[at].relation = relation
                    people[at].checkedAt = capture.capturedAt
                }
                for text in wrote { add(text, capture.capturedAt, to: &people[at]) }
                if capture.kind == .message, !wrote.isEmpty || entry.theyWroteLast == true {
                    people[at].messaged = true
                    people[at].theyWroteLast = entry.theyWroteLast ?? false
                    people[at].lastContact = capture.capturedAt
                }
            }
        }
        for i in people.indices {
            guard let edit = edits[people[i].id] else { continue }
            people[i].groups.merge(edit.groups) { _, mine in mine }
            // A newer capture beats an older correction, so "accepted" still comes through.
            if let relation = edit.relation, let set = edit.relationSetAt, set >= people[i].checkedAt ?? .distantPast {
                people[i].relation = relation
                people[i].checkedAt = set
            }
            for text in edit.messages { add(text, nil, to: &people[i]) }
            if let at = edit.messagedAt {
                people[i].messaged = true
                if at >= people[i].lastContact ?? .distantPast {
                    people[i].lastContact = at
                    people[i].theyWroteLast = false
                }
            }
            people[i].meetingAt = edit.meetingAt
            people[i].met = edit.met ?? false
            people[i].followUpAt = edit.followUpAt
            people[i].notes = edit.notes ?? []
        }
        return people
    }

    /// Screenshots rarely show a unique address, so people are matched by name.
    /// Two profiles with the same name but different addresses stay separate.
    private static func match(_ name: String, slug: String?, headline: String, in people: [Person]) -> Int? {
        let same = people.indices.filter { key(people[$0].name) == name }
        if let slug, let exact = same.first(where: { people[$0].profile == slug }) { return exact }
        let possible = same.filter { slug == nil || people[$0].profile == nil }
        guard possible.count > 1 else { return possible.first }
        let start = key(headline).prefix(20)
        return possible.first { !start.isEmpty && key(people[$0].headline).hasPrefix(start) } ?? possible.first
    }

    /// The same message often shows up in several captures.
    private static func add(_ text: String, _ date: Date?, to person: inout Person) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !person.messages.contains(where: { key($0.text) == key(text) }) else { return }
        person.messages.append(.init(text: text, capturedAt: date))
    }

    static func key(_ text: String) -> String {
        PageParser.nameOnly(text).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func profilePath(_ url: String) -> String? {
        let parts = (URLComponents(string: url)?.path ?? "").split(separator: "/")
        return parts.count >= 2 && parts[0] == "in" ? "/in/\(parts[1].lowercased())" : nil
    }

    private static func day(_ date: Date?) -> String {
        guard let date, date > .distantPast else { return "" }
        return ISO8601DateFormatter().string(from: date)
    }

    public static func csv(_ people: [Person]) -> String {
        Library.csv(rows: [["Name", "Headline", "Industry", "Title", "Why connected", "My label", "Status", "Last checked", "Stage", "Next step", "Due",
                             "Meeting", "What I wrote", "Notes", "Profile"]] + people.map {
            [$0.name, $0.headline, $0.industry, $0.title, $0.reason, $0.label, $0.relation.label,
             $0.checkedAt.map { ISO8601DateFormatter().string(from: $0) } ?? "", $0.stage.label, $0.nextStep?.text ?? "",
             day($0.nextStep?.due), day($0.meetingAt), $0.wrote, $0.notes.map(\.text).joined(separator: "\n\n"),
             $0.profile.map { "https://www.linkedin.com" + $0 } ?? ""]
        })
    }
}
