import AppKit

/// Things you can switch in Settings. Watching copied links and Downloads is off until you turn it on. Finding people and Groq need a key first.
enum Option: String {
    case clip, downloads, autofind, groq
    var isOn: Bool { UserDefaults.standard.object(forKey: rawValue) as? Bool ?? (self == .autofind) }
}

/// Notices new data from Safari and, if you switched them on, copied LinkedIn post links and LinkedIn's data file in Downloads.
@MainActor
final class Watcher {
    var onSaved: ((String) -> Void)?
    var onChange: (() -> Void)?
    private let dashboard: Dashboard
    private var timer: Timer?
    private var ticks = 0
    private var stateDate: Date?
    private var copies = NSPasteboard.general.changeCount
    private var importing = false
    private var reading = false
    private var tries: [String: Int] = [:]

    init(dashboard: Dashboard) { self.dashboard = dashboard }

    func start() {
        stateDate = latestState()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer?.tolerance = 0.3
    }

    func set(_ option: Option, on: Bool) throws {
        // Reading Downloads makes macOS ask for permission now, while you're here to answer.
        if on, option == .downloads { _ = try FileManager.default.contentsOfDirectory(atPath: Self.downloads.path) }
        if on, option == .clip { copies = NSPasteboard.general.changeCount }
        UserDefaults.standard.set(on, forKey: option.rawValue)
    }

    private func tick() {
        ticks += 1
        if Option.clip.isOn { checkClipboard() }
        if ticks % 2 == 0 {
            let date = latestState()
            if date != stateDate { stateDate = date; dashboard.changed(); onChange?() }
        }
        if ticks % 2 == 1 { readCapture() }
        if ticks % 10 == 5, Option.downloads.isOn { checkDownloads() }
    }

    private func latestState() -> Date? {
        let files = try? FileManager.default.contentsOfDirectory(at: Store.stateFolder, includingPropertiesForKeys: [.contentModificationDateKey])
        return files?.compactMap { Self.modified($0) }.max()
    }

    // MARK: Copied post links

    private func checkClipboard() {
        let board = NSPasteboard.general
        guard board.changeCount != copies else { return }
        copies = board.changeCount
        // Only what you copy in Safari, never from another app or a password manager.
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier?.hasPrefix("com.apple.Safari") == true,
              board.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) != true else { return }
        if #available(macOS 15.4, *) {
            guard let item = board.pasteboardItems?.first else { return }
            Task { @MainActor in
                // Tells whether it's a link without reading it. Reading makes newer versions of macOS ask you first.
                let link = (try? await item.detectedPatterns(for: [\.probableWebURL]))?.contains(\.probableWebURL) ?? false
                if link { self.saveCopied(board) }
            }
        } else { saveCopied(board) }
    }

    private func saveCopied(_ board: NSPasteboard) {
        guard let text = board.string(forType: .string), text.count < 2000, text.contains("linkedin.com/") else { return }
        dashboard.call("return await jobTrailCopied(url)", ["url": text]) { [weak self] saved in if saved as? Bool == true { self?.onSaved?("Post saved") } }
    }

    // MARK: Captures from Safari

    private func readCapture() {
        guard !reading, let id = Store.waiting().first(where: { tries[$0, default: 0] < 3 }) else { return }
        reading = true
        tries[id, default: 0] += 1
        Task { @MainActor in
            defer { self.reading = false }
            guard let item = try? Store.capture(id), let shot = try? await Shots.add(item.image, id: id, details: item.details) else { return }
            // It leaves the inbox only once the page has saved it.
            let saved = await withCheckedContinuation { next in self.dashboard.call("return await jobTrailShot(shot)", ["shot": shot]) { next.resume(returning: $0 as? Bool == true) } }
            if saved { Store.clear(id); self.onSaved?("Capture added") }
        }
    }

    // MARK: LinkedIn's data file

    private static let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    private static func modified(_ url: URL) -> Date? { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate }

    private func checkDownloads() {
        guard !importing, let all = try? FileManager.default.contentsOfDirectory(at: Self.downloads, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        var done = UserDefaults.standard.stringArray(forKey: "imported") ?? []
        // LinkedIn's names look like Basic_LinkedInDataExport_12-23-2026.zip. Safari may have unzipped it into a folder.
        var found: [(url: URL, date: Date, id: String)] = []
        for url in all where url.lastPathComponent.range(of: "linkedin.*export", options: [.regularExpression, .caseInsensitive]) != nil {
            guard ["zip", ""].contains(url.pathExtension.lowercased()), let date = Self.modified(url), date < Date(timeIntervalSinceNow: -4) else { continue }
            let id = "\(url.lastPathComponent)|\(Int(date.timeIntervalSince1970))"
            if !done.contains(id) { found.append((url, date, id)) }
        }
        found.sort { $0.date < $1.date }
        guard let next = found.first else { return }
        done.append(next.id)
        UserDefaults.standard.set(Array(done.suffix(50)), forKey: "imported")
        let files = next.url.pathExtension.isEmpty ? ["Invitations.csv", "Connections.csv"].map(next.url.appendingPathComponent) : [next.url]
        let send = files.compactMap { file -> [String: String]? in
            guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size < 300_000_000, let data = try? Data(contentsOf: file) else { return nil }
            return ["name": file.lastPathComponent, "data": data.base64EncodedString()]
        }
        guard !send.isEmpty else { return }
        importing = true
        dashboard.call("return await jobTrailFile(files)", ["files": send]) { [weak self] ok in
            self?.importing = false
            if ok as? Bool == true { self?.onSaved?("LinkedIn file imported") }
        }
    }
}
