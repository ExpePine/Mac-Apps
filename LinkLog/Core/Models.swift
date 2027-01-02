import Foundation

/// What a capture shows. Raw values are shared with the extension's popup.
public enum CaptureKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case post, profile, connections, message, notification, company, job, other

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .post: return "Posts"
        case .profile: return "Profiles"
        case .connections: return "Connections"
        case .message: return "Messages"
        case .notification: return "Notifications"
        case .company: return "Companies"
        case .job: return "Jobs"
        case .other: return "Other"
        }
    }
}

/// One line of recognised text. Coordinates run 0...1 from the top left of the screenshot.
public struct TextLine: Codable, Equatable, Sendable {
    public var text: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(text: String, x: Double, y: Double, width: Double = 0.2, height: Double = 0.015) {
        self.text = text
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// A job description read from a job page.
public struct Job: Codable, Equatable, Sendable {
    public var title: String
    public var company: String
    public var location: String
    public var experience: String
    public var salary: String
    public var skills: [String]
    public var description: String

    /// From the extension's message. Nil without a title and a description.
    init?(message: [String: Any]) {
        func text(_ key: String) -> String {
            (message[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        title = text("title")
        company = text("company")
        location = text("location")
        experience = text("experience")
        salary = text("salary")
        skills = message["skills"] as? [String] ?? []
        description = text("description")
        guard !title.isEmpty, !description.isEmpty else { return nil }
    }

    public var facts: String { [company, location, experience, salary].filter { !$0.isEmpty }.joined(separator: ", ") }
}

/// Lists the user keeps by hand.
public enum NameList: String, CaseIterable, Identifiable, Sendable {
    case companies, roles
    public var id: String { rawValue }
    public var label: String { self == .companies ? "Companies" : "Job roles" }
}

public enum JobStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case saved, applied, interviewing, closed
    public var id: String { rawValue }
    public var label: String { rawValue.capitalized }
}

/// Something a person said about what is happening in a sector.
public struct SectorPoint: Codable, Equatable, Sendable {
    public var sector: String
    public var point: String
    public init(sector: String, point: String) {
        self.sector = sector
        self.point = point
    }
}

/// One person or post found in a capture. A single screenshot can hold several.
public struct Entry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var headline: String
    public var detail: String
    public var when: String
    public var degree: String
    public var reactions: Int?
    public var comments: Int?
    public var reposts: Int?
    // Optional, so libraries saved before these existed still open.
    public var isPerson: Bool?
    public var relation: Relation?
    /// Keyed by Facet.
    public var groups: [String: String]?
    /// What the user wrote to this person.
    public var myMessages: [String]?
    /// In a conversation, true if the last message is theirs.
    public var theyWroteLast: Bool?
    public var insights: [SectorPoint]?

    public init(id: UUID = UUID(), name: String = "", headline: String = "", detail: String = "",
                when: String = "", degree: String = "", reactions: Int? = nil,
                comments: Int? = nil, reposts: Int? = nil) {
        self.id = id
        self.name = name
        self.headline = headline
        self.detail = detail
        self.when = when
        self.degree = degree
        self.reactions = reactions
        self.comments = comments
        self.reposts = reposts
    }
}

/// What the extension hands over: everything except the image, which sits beside it.
public struct PendingCapture: Codable, Equatable, Sendable {
    public var id: UUID
    public var capturedAt: Date
    public var url: String
    public var pageTitle: String
    public var requestedKind: CaptureKind?
    public var note: String
    public var imageFile: String
    public var job: Job?

    public init(id: UUID, capturedAt: Date, url: String, pageTitle: String,
                requestedKind: CaptureKind?, note: String, imageFile: String) {
        self.id = id
        self.capturedAt = capturedAt
        self.url = url
        self.pageTitle = pageTitle
        self.requestedKind = requestedKind
        self.note = note
        self.imageFile = imageFile
    }
}

/// A processed capture as kept in the app's library.
public struct Capture: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var capturedAt: Date
    public var url: String
    public var pageTitle: String
    public var kind: CaptureKind
    public var note: String
    public var imageFile: String
    public var entries: [Entry]
    /// Text read on this Mac, with positions.
    public var lines: [TextLine]
    /// Groq's reading, once it arrives.
    public var summary = ""
    public var topics: [String] = []
    public var text = ""
    public var kindChosen = false
    public var waitingForGroq = false
    public var job: Job?
    public var jobStatus: JobStatus?
    /// People found at the job's company. Nil until searched.
    public var contacts: [Contact]?
    /// Set when reading failed, so the user can see it and retry.
    public var problem: String?

    public init(id: UUID, capturedAt: Date, url: String, pageTitle: String, kind: CaptureKind,
                note: String, imageFile: String, entries: [Entry], lines: [TextLine], problem: String? = nil) {
        self.id = id
        self.capturedAt = capturedAt
        self.url = url
        self.pageTitle = pageTitle
        self.kind = kind
        self.note = note
        self.imageFile = imageFile
        self.entries = entries
        self.lines = lines
        self.problem = problem
    }

    public var title: String {
        if let job { return job.title }
        let names = entries.map(\.name).filter { !$0.isEmpty }
        if let first = names.first {
            return names.count > 1 ? "\(first) and \(names.count - 1) more" : first
        }
        let cleaned = PageParser.cleanTitle(pageTitle)
        return cleaned.isEmpty ? kind.label : cleaned
    }

    public var recognisedText: String { text.isEmpty ? lines.map(\.text).joined(separator: "\n") : text }

    public func matches(_ query: String) -> Bool {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return true }
        var parts = [pageTitle, url, note, summary, recognisedText] + topics
        if let job { parts += [job.title, job.facts, job.description] + job.skills }
        for e in entries { parts += [e.name, e.headline, e.detail] }
        let haystack = parts.joined(separator: "\n").lowercased()
        return words.allSatisfy { haystack.contains($0) }
    }
}
