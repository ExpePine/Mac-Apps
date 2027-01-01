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
    @Published private(set) var people: [Person] = []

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
            refreshPeople()
            inbox = try Inbox.shared()
        } catch {
            problem = error.localizedDescription
        }
        // A light check of one small folder; it also picks up captures made while the app was closed.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.importPending()
                await self?.readWaiting()
            }
        }
        Task { await importPending() }
    }

    func importPending() async {
        guard !isImporting, library != nil, let inbox else { return }
        let waiting = inbox.pending()
        guard !waiting.isEmpty else { return }
        isImporting = true
        defer { isImporting = false }

        for item in waiting {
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
            refreshPeople()
            return true
        } catch {
            problem = "LinkLog couldn't save: \(error.localizedDescription)"
            return false
        }
    }
}
