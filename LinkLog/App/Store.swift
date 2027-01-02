import AppKit
import Combine
import Foundation

/// Connects the shared inbox, text recognition and the saved library to the window.
@MainActor
final class Store: ObservableObject {
    @Published private(set) var captures: [Capture] = []
    @Published private(set) var isImporting = false
    @Published var problem: String?

    /// Shown in the window while captures wait for Groq.
    @Published private(set) var groqStatus: String?
    @Published private(set) var hasKey = Keychain.load() != nil
    @Published var useGroq = UserDefaults.standard.object(forKey: "useGroq") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useGroq, forKey: "useGroq"); pausedUntil = .distantPast }
    }
    @Published var model = UserDefaults.standard.string(forKey: "groqModel") ?? GroqReader.defaultModel {
        didSet { UserDefaults.standard.set(model, forKey: "groqModel") }
    }

    /// Tells Groq which messages are the user's own.
    @Published var myName = UserDefaults.standard.string(forKey: "myName") ?? "" {
        didSet {
            UserDefaults.standard.set(myName, forKey: "myName")
            refreshPeople()
        }
    }
    /// The choices for each way of grouping, as comma-separated text the user can edit.
    @Published var optionText = Dictionary(uniqueKeysWithValues: Facet.allCases.map {
        ($0, UserDefaults.standard.string(forKey: "options-\($0.rawValue)") ?? $0.defaults.joined(separator: ", "))
    }) {
        didSet { for (facet, text) in optionText { UserDefaults.standard.set(text, forKey: "options-\(facet.rawValue)") } }
    }
    func options(_ facet: Facet) -> [String] {
        var seen = Set<String>()
        return (optionText[facet] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    /// Used when Groq drafts a message.
    @Published var goal = UserDefaults.standard.string(forKey: "goal")
        ?? "Arrange a short meeting to learn what is happening in their sector" {
        didSet { UserDefaults.standard.set(goal, forKey: "goal") }
    }
    @Published private(set) var people: [Person] = []
    @Published private(set) var insights: [Insight] = []
    @Published private(set) var summaries: [String: SectorSummary] = [:]

    @Published private(set) var lines: [JDLine] = []
    @Published private(set) var lists: [NameList: [String]] = [:]

    /// People search, through Serper.
    @Published private(set) var hasSearchKey = Keychain.load(.serper) != nil
    @Published private(set) var searching: UUID?
    @Published private(set) var searchProblem: String?
    @Published var autoSearch = UserDefaults.standard.object(forKey: "autoSearch") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoSearch, forKey: "autoSearch") }
    }
    /// Keeps automatic searching from using up the free allowance. Each job takes two searches.
    static let autoJobsPerDay = 15
    private var searchPausedUntil = Date.distantPast

    private var pausedUntil = Date.distantPast
    private var isReading = false
    private var library: Library?
    private var inbox: Inbox?
    private var timer: Timer?

    init() {
        do {
            let opened = try Library(folder: Inbox.sharedRoot())
            library = opened
            captures = opened.captures
            lines = opened.lines
            lists = opened.lists
            refreshPeople()
            inbox = try Inbox.shared()
        } catch {
            problem = error.localizedDescription
        }
        // A light check of one small folder; it also picks up captures made while the app was closed.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.importPending()
                self?.importLines()
                await self?.findPeopleForNewJobs()
                await self?.readWaiting()
                self?.showDueCount()
            }
        }
        Task { await importPending() }
    }

    /// Runs after captures are imported, so lines can be matched to a job saved at the same moment.
    private func importLines() {
        guard !isImporting, let inbox else { return }
        for item in inbox.pendingLines() {
            guard change({ try $0.add(item) }) else { return }
            inbox.remove(item)
        }
    }

    func add(_ pasted: String, to list: NameList) { change { try $0.add(pasted, to: list) } }
    func remove(_ name: String, from list: NameList) { change { try $0.remove(name, from: list) } }

    func deleteLine(_ id: UUID) { change { try $0.deleteLine(id) } }

    /// Searches once for each open job, newest first.
    private func findPeopleForNewJobs() async {
        guard autoSearch, hasSearchKey, searching == nil, Date() >= searchPausedUntil,
              let next = captures.first(where: {
                  $0.contacts == nil && $0.jobStatus != .closed && !PeopleFinder.queries(company: $0.job?.company ?? "").isEmpty
              }) else { return }
        let defaults = UserDefaults.standard
        let today = Date().formatted(.iso8601.year().month().day())
        let used = defaults.string(forKey: "searchDay") == today ? defaults.integer(forKey: "searchCount") : 0
        guard used < Self.autoJobsPerDay else { return }
        defaults.set(today, forKey: "searchDay")
        defaults.set(used + 1, forKey: "searchCount")
        await findPeople(for: next)
    }

    func findPeople(for capture: Capture) async {
        guard searching == nil, let company = capture.job?.company, let key = Keychain.load(.serper) else { return }
        searching = capture.id
        defer { searching = nil }
        do {
            let found = try await SerperClient.people(at: company, key: key)
            searchProblem = nil
            // The job may have been edited or deleted in the meantime.
            guard var current = captures.first(where: { $0.id == capture.id }) else { return }
            current.contacts = found
            change { try $0.update(current) }
        } catch {
            searchProblem = error is URLError ? "Serper can't be reached. Check your connection." : error.localizedDescription
            searchPausedUntil = error as? SearchError == .badKey ? .distantFuture : Date().addingTimeInterval(1800)
        }
    }

    func saveSearchKey(_ key: String) {
        do {
            try Keychain.save(key, .serper)
            hasSearchKey = Keychain.load(.serper) != nil
            searchPausedUntil = .distantPast
            searchProblem = nil
        } catch {
            problem = "The key couldn't be saved: \(error.localizedDescription)"
        }
    }

    func importPending() async {
        guard !isImporting, library != nil, let inbox else { return }
        let waiting = inbox.pending()
        guard !waiting.isEmpty else { return }
        isImporting = true
        defer { isImporting = false }

        for item in waiting {
            if let job = item.job {
                guard importJob(job, from: item, inbox) else { return }
                continue
            }
            var lines: [TextLine] = []
            var failure: String?
            do { lines = try await TextRecognizer.lines(in: inbox.imageURL(item)) }
            catch { failure = "Text couldn't be read: \(error.localizedDescription)" }

            let kind = item.requestedKind ?? PageParser.kind(forURL: item.url)
            var capture = Capture(
                id: item.id, capturedAt: item.capturedAt, url: item.url, pageTitle: item.pageTitle, kind: kind,
                note: item.note, imageFile: item.imageFile,
                entries: PageParser.entries(kind: kind, pageTitle: item.pageTitle, lines: lines),
                lines: lines, problem: failure)
            capture.kindChosen = item.requestedKind != nil
            capture.waitingForGroq = true
            guard change({ try $0.add(capture, imageAt: inbox.imageURL(item)) }) else { return }
            inbox.remove(item)
        }
    }

    /// Job pages arrive as text, so they need no reading. Saving one again refreshes it and keeps its status and note.
    private func importJob(_ job: Job, from item: PendingCapture, _ inbox: Inbox) -> Bool {
        if var known = library?.savedJob(at: item.url) {
            known.job = job
            known.capturedAt = item.capturedAt
            guard change({ try $0.update(known) }) else { return false }
        } else {
            var capture = Capture(id: item.id, capturedAt: item.capturedAt, url: item.url, pageTitle: item.pageTitle, kind: .job,
                                  note: item.note, imageFile: item.imageFile, entries: [], lines: [])
            capture.kindChosen = true
            capture.job = job
            guard change({ try $0.add(capture, imageAt: inbox.imageURL(item)) }) else { return false }
        }
        inbox.remove(item)
        return true
    }

    /// Sends waiting captures to Groq, oldest first, one at a time.
    func readWaiting() async {
        guard !isReading, useGroq, Date() >= pausedUntil,
              let next = captures.last(where: \.waitingForGroq), let key = Keychain.load() else {
            if !useGroq || !captures.contains(where: \.waitingForGroq) { groqStatus = nil }
            return
        }
        isReading = true
        defer { isReading = false }
        groqStatus = "Groq is reading \(captures.filter(\.waitingForGroq).count) waiting"

        var result = next
        do {
            guard let image = imageURL(next) else { return }
            result.apply(try await GroqClient.read(image: image, capture: next, model: model, key: key,
                                                    myName: myName, options: Dictionary(uniqueKeysWithValues: Facet.allCases.map { ($0, options($0)) })))
        } catch GroqError.busy(let wait) {
            pause(wait, "Groq's limit is reached. Trying again")
            return
        } catch GroqError.badKey {
            pausedUntil = .distantFuture // until a new key is saved
            groqStatus = GroqError.badKey.errorDescription
            return
        } catch is URLError {
            pause(60, "Groq can't be reached. Trying again")
            return
        } catch {
            result.waitingForGroq = false
            result.problem = error.localizedDescription + " The details below were read on this Mac."
        }
        // Skip if the capture was edited or deleted in the meantime.
        if captures.first(where: { $0.id == next.id }) == next { change { try $0.update(result) } }
    }

    private func pause(_ seconds: TimeInterval, _ reason: String) {
        pausedUntil = Date().addingTimeInterval(seconds)
        groqStatus = "\(reason) at \(pausedUntil.formatted(date: .omitted, time: .shortened))."
    }

    func saveKey(_ key: String) {
        do {
            try Keychain.save(key)
            hasKey = Keychain.load() != nil
            pausedUntil = .distantPast
            groqStatus = nil
        } catch {
            problem = "The key couldn't be saved: \(error.localizedDescription)"
        }
    }

    /// The user's own edits win over a reading that hasn't arrived yet.
    func save(_ edited: Capture) {
        var capture = edited
        capture.waitingForGroq = false
        change { try $0.update(capture) }
    }

    func edit(_ person: Person, _ edit: @escaping (inout PersonEdit) -> Void) { change { try $0.edit(person.id, edit) } }

    private func refreshPeople() {
        people = People.build(from: captures, edits: library?.edits ?? [:], myName: myName)
        insights = Insights.build(from: captures, people: people)
        summaries = library?.summaries ?? [:]
        showDueCount()
    }

    /// The number on the Dock icon: next steps that are due.
    private func showDueCount() {
        let due = people.filter { ($0.nextStep?.due ?? .distantFuture) <= Date() }.count
        NSApp?.dockTile.badgeLabel = due > 0 ? "\(due)" : nil
    }

    var canWrite: Bool { useGroq && hasKey }

    /// Asks Groq for text. Returns nil after showing the reason it failed.
    private func write(_ prompt: (system: String, user: String)) async -> String? {
        guard useGroq, let key = Keychain.load() else { return nil }
        do {
            return try await GroqClient.write(prompt, model: model, key: key)
        } catch GroqError.busy(let wait) {
            problem = "Groq's limit is reached. Try again in about \(Int(wait.rounded(.up))) seconds."
        } catch {
            problem = error.localizedDescription
        }
        return nil
    }

    func draft(for person: Person) async -> String? {
        await write(GroqWriter.draft(for: person, goal: goal, myName: myName, insights: insights))
    }

    func summarize(_ sector: String, _ insights: [Insight]) async {
        let sources = GroqWriter.sources(insights)
        guard let text = await write(GroqWriter.summary(sector: sector, sources: sources)) else { return }
        change { try $0.summarize(sector, SectorSummary(text: text, sources: sources, madeAt: Date())) }
    }

    func delete(_ id: UUID) { change { try $0.delete(id) } }

    /// Reads the saved screenshot again, replacing the details.
    func reprocess(_ capture: Capture) async {
        guard let image = imageURL(capture) else { return }
        var updated = capture
        do {
            updated.lines = try await TextRecognizer.lines(in: image)
            updated.entries = PageParser.entries(kind: updated.kind, pageTitle: updated.pageTitle, lines: updated.lines)
            updated.problem = nil
            updated.summary = ""
            updated.topics = []
            updated.text = ""
            updated.kindChosen = true
            updated.waitingForGroq = true
        } catch {
            updated.problem = "Text couldn't be read: \(error.localizedDescription)"
        }
        change { try $0.update(updated) }
        await readWaiting()
    }

    func imageURL(_ capture: Capture) -> URL? { library?.imageURL(capture) }

    @discardableResult
    private func change(_ edit: (inout Library) throws -> Void) -> Bool {
        guard var copy = library else { return false }
        do {
            try edit(&copy)
            library = copy
            captures = copy.captures
            lines = copy.lines
            lists = copy.lists
            refreshPeople()
            return true
        } catch {
            problem = "LinkLog couldn't save: \(error.localizedDescription)"
            return false
        }
    }
}
