import Foundation

public enum LinkLogError: LocalizedError, Equatable {
    case notSupported, noJob, badImage, imageTooLarge, noSharedFolder, badMessage, noLines, tooManyLines

    public var errorDescription: String? {
        switch self {
        case .notSupported: return "Open a LinkedIn page or a Naukri job first."
        case .noJob: return "No job description found. Open one job, then press the button again."
        case .badImage: return "Safari didn't return a usable screenshot."
        case .imageTooLarge: return "The screenshot is too large to save."
        case .noSharedFolder: return "LinkLog's folder isn't available. Open the LinkLog app once, then try again."
        case .noLines: return "Paste some lines first."
        case .tooManyLines: return "That's too much text at once. Paste fewer lines."
        case .badMessage: return "The capture was incomplete."
        }
    }
}

/// The folder both programs can reach. The extension writes here; the app reads and empties it.
public struct Inbox: Sendable {
    public static let maxImageBytes = 40 * 1024 * 1024
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    /// ~/Library/Application Support/LinkLog, which both sandboxes are allowed to use.
    /// Looks up the real home folder, because a sandboxed program is otherwise told its container's.
    public static func sharedRoot() throws -> URL {
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { throw LinkLogError.noSharedFolder }
        return URL(fileURLWithPath: String(cString: home), isDirectory: true)
            .appendingPathComponent("Library/Application Support/LinkLog", isDirectory: true)
    }

    public static func shared() throws -> Inbox {
        Inbox(folder: try sharedRoot().appendingPathComponent("Inbox", isDirectory: true))
    }

    /// Checks a message from the popup and saves it. Returns the new capture's id.
    @discardableResult
    public func receive(_ message: [String: Any], now: Date = Date()) throws -> UUID {
        if let pasted = message["lines"] as? String { return try receive(lines: pasted, message, now: now) }
        guard let url = message["url"] as? String, let image = message["image"] as? String else {
            throw LinkLogError.badMessage
        }
        let job = (message["job"] as? [String: Any]).flatMap(Job.init(message:))
        guard PageParser.isLinkedIn(url) || PageParser.isNaukri(url) else { throw LinkLogError.notSupported }
        guard PageParser.isLinkedIn(url) || job != nil else { throw LinkLogError.noJob }
        let (data, ext) = try Self.decode(image)

        let id = UUID()
        var pending = PendingCapture(
            id: id, capturedAt: now, url: url,
            pageTitle: message["title"] as? String ?? "",
            requestedKind: (message["kind"] as? String).flatMap(CaptureKind.init(rawValue:)),
            note: message["note"] as? String ?? "",
            imageFile: "\(id.uuidString).\(ext)")
        if PageParser.isNaukri(url) { pending.job = job }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let imageURL = folder.appendingPathComponent(pending.imageFile)
        try data.write(to: imageURL, options: .atomic)
        do {
            // Written last: a .json file means the capture is complete.
            try JSONEncoder().encode(pending)
                .write(to: folder.appendingPathComponent("\(id.uuidString).json"), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: imageURL)
            throw error
        }
        return id
    }

    /// Pasted lines are welcome from any page, such as a company's own careers site.
    private func receive(lines pasted: String, _ message: [String: Any], now: Date) throws -> UUID {
        guard pasted.count <= JDLines.maxCharacters else { throw LinkLogError.tooManyLines }
        let lines = JDLines.split(pasted)
        guard !lines.isEmpty else { throw LinkLogError.noLines }
        let item = PendingLines(id: UUID(), addedAt: now, url: message["url"] as? String ?? "",
                                pageTitle: message["title"] as? String ?? "", lines: lines)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(item).write(to: file(item), options: .atomic)
        return item.id
    }

    private func file(_ item: PendingLines) -> URL { folder.appendingPathComponent("\(item.id.uuidString).lines") }

    public func pendingLines() -> [PendingLines] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "lines" }
            .compactMap { try? JSONDecoder().decode(PendingLines.self, from: Data(contentsOf: $0)) }
            .sorted { $0.addedAt < $1.addedAt }
    }

    public func remove(_ item: PendingLines) { try? FileManager.default.removeItem(at: file(item)) }

    static func decode(_ dataURL: String) throws -> (Data, String) {
        let types = ["data:image/png;base64,": "png", "data:image/jpeg;base64,": "jpg"]
        guard let (prefix, ext) = types.first(where: { dataURL.hasPrefix($0.key) }) else { throw LinkLogError.badImage }
        let body = dataURL.dropFirst(prefix.count)
        guard body.utf8.count / 4 * 3 <= maxImageBytes else { throw LinkLogError.imageTooLarge }
        guard let data = Data(base64Encoded: String(body)), !data.isEmpty else { throw LinkLogError.badImage }
        let isPNG = data.starts(with: [0x89, 0x50, 0x4E, 0x47])
        let isJPEG = data.starts(with: [0xFF, 0xD8, 0xFF])
        guard ext == "png" ? isPNG : isJPEG else { throw LinkLogError.badImage }
        return (data, ext)
    }

    public func pending() -> [PendingCapture] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? JSONDecoder().decode(PendingCapture.self, from: Data(contentsOf: $0)) }
            .sorted { $0.capturedAt < $1.capturedAt }
    }

    public func imageURL(_ item: PendingCapture) -> URL { folder.appendingPathComponent(item.imageFile) }

    public func remove(_ item: PendingCapture) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("\(item.id.uuidString).json"))
        try? FileManager.default.removeItem(at: imageURL(item))
    }
}
