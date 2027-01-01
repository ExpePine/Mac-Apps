import Combine
import Foundation

/// Connects the shared inbox, text recognition and the saved library to the window.
@MainActor
final class Store: ObservableObject {
    @Published private(set) var captures: [Capture] = []
    @Published private(set) var isImporting = false
    @Published var problem: String?

    private var library: Library?
    private var inbox: Inbox?
    private var timer: Timer?

    init() {
        do {
            let opened = try Library(folder: Inbox.sharedRoot())
            library = opened
            captures = opened.captures
            inbox = try Inbox.shared()
        } catch {
            problem = error.localizedDescription
        }
        // A light check of one small folder; it also picks up captures made while the app was closed.
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.importPending() }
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
            let capture = Capture(
                id: item.id, capturedAt: item.capturedAt, url: item.url, pageTitle: item.pageTitle, kind: kind,
                note: item.note, imageFile: item.imageFile,
                entries: PageParser.entries(kind: kind, pageTitle: item.pageTitle, lines: lines),
                lines: lines, problem: failure)
            guard change({ try $0.add(capture, imageAt: inbox.imageURL(item)) }) else { return }
            inbox.remove(item)
        }
    }

    func update(_ capture: Capture) { change { try $0.update(capture) } }

    func delete(_ id: UUID) { change { try $0.delete(id) } }

    /// Reads the saved screenshot again, replacing the entries.
    func reprocess(_ capture: Capture) async {
        guard let image = imageURL(capture) else { return }
        var updated = capture
        do {
            updated.lines = try await TextRecognizer.lines(in: image)
            updated.entries = PageParser.entries(kind: updated.kind, pageTitle: updated.pageTitle, lines: updated.lines)
            updated.problem = nil
        } catch {
            updated.problem = "Text couldn't be read: \(error.localizedDescription)"
        }
        update(updated)
    }

    func imageURL(_ capture: Capture) -> URL? { library?.imageURL(capture) }

    @discardableResult
    private func change(_ edit: (inout Library) throws -> Void) -> Bool {
        guard var copy = library else { return false }
        do {
            try edit(&copy)
            library = copy
            captures = copy.captures
            return true
        } catch {
            problem = "LinkLog couldn't save: \(error.localizedDescription)"
            return false
        }
    }
}
