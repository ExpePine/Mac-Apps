import Foundation

/// The app's saved captures: one JSON index plus a folder of screenshots.
public struct Library {
    public let folder: URL
    public private(set) var captures: [Capture]
    public private(set) var edits: [String: PersonEdit] = [:]

    public private(set) var summaries: [String: SectorSummary] = [:]

    public private(set) var lines: [JDLine] = []

    public private(set) var lists: [NameList: [String]] = [:]

    private func listFile(_ list: NameList) -> URL { folder.appendingPathComponent("\(list.rawValue).json") }
    private var linesFile: URL { folder.appendingPathComponent("lines.json") }
    private var index: URL { folder.appendingPathComponent("library.json") }
    private var editsFile: URL { folder.appendingPathComponent("people.json") }
    private var summariesFile: URL { folder.appendingPathComponent("sectors.json") }
    private var images: URL { folder.appendingPathComponent("Screenshots", isDirectory: true) }

    /// Throws if an existing library can't be read, so it is never overwritten with an empty one.
    public init(folder: URL) throws {
        self.folder = folder
        captures = []
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Screenshots"),
                                                withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: index.path) {
            captures = try JSONDecoder().decode([Capture].self, from: Data(contentsOf: index))
        }
        if FileManager.default.fileExists(atPath: editsFile.path) {
            edits = try JSONDecoder().decode([String: PersonEdit].self, from: Data(contentsOf: editsFile))
        }
        if FileManager.default.fileExists(atPath: summariesFile.path) {
            summaries = try JSONDecoder().decode([String: SectorSummary].self, from: Data(contentsOf: summariesFile))
        }
        if FileManager.default.fileExists(atPath: linesFile.path) {
            lines = try JSONDecoder().decode([JDLine].self, from: Data(contentsOf: linesFile))
        }
        for list in NameList.allCases where FileManager.default.fileExists(atPath: listFile(list).path) {
            lists[list] = try JSONDecoder().decode([String].self, from: Data(contentsOf: listFile(list)))
        }
    }

    public func imageURL(_ capture: Capture) -> URL { images.appendingPathComponent(capture.imageFile) }

    /// Copies the screenshot in and saves. The caller empties the inbox afterwards, so a crash can't lose a capture.
    public mutating func add(_ capture: Capture, imageAt source: URL) throws {
        guard !captures.contains(where: { $0.id == capture.id }) else { return }
        try Data(contentsOf: source).write(to: imageURL(capture), options: .atomic)
        try save([capture] + captures)
    }

    public mutating func update(_ capture: Capture) throws {
        try save(captures.map { $0.id == capture.id ? capture : $0 })
    }

    public mutating func delete(_ id: UUID) throws {
        guard let gone = captures.first(where: { $0.id == id }) else { return }
        try save(captures.filter { $0.id != id })
        try? FileManager.default.removeItem(at: imageURL(gone))
    }

    public mutating func edit(_ person: String, _ change: (inout PersonEdit) -> Void) throws {
        var new = edits
        change(&new[person, default: PersonEdit()])
        try JSONEncoder().encode(new).write(to: editsFile, options: .atomic)
        edits = new
    }

    public mutating func summarize(_ sector: String, _ summary: SectorSummary) throws {
        var new = summaries
        new[sector] = summary
        try JSONEncoder().encode(new).write(to: summariesFile, options: .atomic)
        summaries = new
    }

    /// Names the job from its saved page, or from the page title. Skips lines this job already has.
    public mutating func add(_ item: PendingLines) throws {
        let saved = savedJob(at: item.url)?.job
        let page = JDLines.page(item.url)
        let known = Set(lines.filter { JDLines.page($0.url) == page }.map { $0.text.lowercased() })
        let new = item.lines.filter { !known.contains($0.lowercased()) }.map {
            JDLine(id: UUID(), text: $0, jobTitle: saved?.title ?? PageParser.cleanTitle(item.pageTitle),
                   company: saved?.company ?? "", url: item.url, addedAt: item.addedAt)
        }
        try save(lines: lines + new)
    }

    public mutating func deleteLine(_ id: UUID) throws { try save(lines: lines.filter { $0.id != id }) }

    /// Adds one name per pasted line, skipping any already there, and keeps the list in A to Z order.
    public mutating func add(_ pasted: String, to list: NameList) throws {
        let old = lists[list] ?? []
        let known = Set(old.map { $0.lowercased() })
        let new = JDLines.split(pasted).filter { !known.contains($0.lowercased()) }
        try save((old + new).sorted { $0.lowercased() < $1.lowercased() }, as: list)
    }

    public mutating func remove(_ name: String, from list: NameList) throws {
        try save((lists[list] ?? []).filter { $0 != name }, as: list)
    }

    private mutating func save(_ names: [String], as list: NameList) throws {
        try JSONEncoder().encode(names).write(to: listFile(list), options: .atomic)
        lists[list] = names
    }

    private mutating func save(lines new: [JDLine]) throws {
        try JSONEncoder().encode(new).write(to: linesFile, options: .atomic)
        lines = new
    }

    private mutating func save(_ new: [Capture]) throws {
        try JSONEncoder().encode(new).write(to: index, options: .atomic)
        captures = new
    }

    // MARK: Export

    public static func csv(_ captures: [Capture]) -> String {
        let dates = ISO8601DateFormatter()
        var rows = [["Captured", "Type", "Name", "Headline", "Degree", "When", "Text",
                     "Reactions", "Comments", "Reposts", "Summary", "Topics", "Note", "Page", "URL"]]
        for c in captures {
            for e in c.entries.isEmpty ? [Entry(detail: c.recognisedText)] : c.entries {
                rows.append([dates.string(from: c.capturedAt), c.kind.label, e.name, e.headline, e.degree, e.when,
                             e.detail, e.reactions.map(String.init) ?? "", e.comments.map(String.init) ?? "",
                             e.reposts.map(String.init) ?? "", c.summary,
                             c.topics.joined(separator: "; "), c.note, c.pageTitle, c.url])
            }
        }
        return csv(rows: rows)
    }

    public static func jobsCSV(_ captures: [Capture]) -> String {
        let dates = ISO8601DateFormatter()
        var rows = [["Saved", "Status", "Title", "Company", "Location", "Experience", "Salary", "Skills", "Description", "Note", "URL"]]
        for c in captures {
            var row = [dates.string(from: c.capturedAt), (c.jobStatus ?? .saved).label, c.title]
            if let job = c.job {
                row += [job.company, job.location, job.experience, job.salary, job.skills.joined(separator: "; "), job.description]
            } else {
                row += ["", "", "", "", "", c.recognisedText]
            }
            rows.append(row + [c.note, c.url])
        }
        return csv(rows: rows)
    }

    /// The same job page saved earlier. Tracking details after the "?" are ignored.
    public func savedJob(at url: String) -> Capture? {
        func page(_ url: String) -> String? { URLComponents(string: url).map { ($0.host ?? "") + $0.path } }
        return captures.first { $0.job != nil && page($0.url) == page(url) }
    }

    static func csv(rows: [[String]]) -> String {
        rows.map { $0.map(csvField).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    static func csvField(_ value: String) -> String {
        // Captured text is other people's writing: stop spreadsheets from running it as a formula.
        let safe = value.first.map { "=+-@\t\r".contains($0) } == true ? "'" + value : value
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
