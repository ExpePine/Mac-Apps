import Foundation

/// The folder the app and the Safari extension share. The extension writes `state`, the app writes `ops.json`
/// (changes made in the app that Safari hasn't picked up yet), so the two never write the same file.
enum Store {
    static let folder: URL = {
        // In the sandboxed extension NSHomeDirectory() is its own container, so ask the system for the real home folder.
        let home = getpwuid(getuid()).flatMap { String(cString: $0.pointee.pw_dir, encoding: .utf8) } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent("Library/Application Support/Job Trail", isDirectory: true)
    }()
    static var stateFolder: URL { folder.appendingPathComponent("state", isDirectory: true) }
    private static var opsFile: URL { folder.appendingPathComponent("ops.json") }

    static func prepare() throws {
        try FileManager.default.createDirectory(at: stateFolder, withIntermediateDirectories: true)
    }

    /// Each part of the data as JSON text, by name.
    static func state() -> [String: String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: stateFolder, includingPropertiesForKeys: nil)) ?? []
        var out: [String: String] = [:]
        for file in files where file.pathExtension == "json" {
            if let text = try? String(contentsOf: file, encoding: .utf8), isJSON(text) { out[file.deletingPathExtension().lastPathComponent] = text }
        }
        return out
    }

    static func save(_ state: [String: String]) throws {
        try prepare()
        for (key, text) in state {
            guard !key.isEmpty, key.count < 40, key.allSatisfy({ $0.isASCII && $0.isLetter }), isJSON(text) else { throw CocoaError(.fileWriteInvalidFileName) }
            try Data(text.utf8).write(to: stateFolder.appendingPathComponent(key + ".json"), options: .atomic)
        }
    }

    /// Changes Safari hasn't applied yet, as a JSON array of `{id, m}`.
    static func ops() -> [[String: Any]] {
        guard let data = try? Data(contentsOf: opsFile), let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        let last = (try? String(contentsOf: stateFolder.appendingPathComponent("lastOp.json"), encoding: .utf8)).flatMap(Double.init) ?? 0
        return list.filter { ($0["id"] as? NSNumber)?.doubleValue ?? 0 > last }
    }

    static func opsText() -> String {
        (try? JSONSerialization.data(withJSONObject: ops())).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    static func add(op text: String) throws {
        guard let op = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], op["id"] is NSNumber else { throw CocoaError(.coderInvalidValue) }
        try prepare()
        try JSONSerialization.data(withJSONObject: ops() + [op]).write(to: opsFile, options: .atomic)
    }

    // MARK: Captures, left by the extension for the app to read

    private static var inbox: URL { folder.appendingPathComponent("Inbox", isDirectory: true) }

    /// A screenshot of the LinkedIn page you pressed Capture on.
    static func receive(_ message: [String: Any]) throws {
        func refuse(_ why: String) -> NSError { NSError(domain: "JobTrail", code: 1, userInfo: [NSLocalizedDescriptionKey: why]) }
        guard let address = message["url"] as? String, let parts = URLComponents(string: address), parts.scheme == "https", let host = parts.host?.lowercased(),
              host == "linkedin.com" || host.hasSuffix(".linkedin.com") else { throw refuse("This page isn’t on LinkedIn, so nothing was saved.") }
        let prefix = "data:image/jpeg;base64,"
        guard let image = message["image"] as? String, image.hasPrefix(prefix), image.utf8.count < 50_000_000,
              let data = Data(base64Encoded: String(image.dropFirst(prefix.count))), data.starts(with: [0xFF, 0xD8, 0xFF]) else { throw refuse("Safari didn’t return a usable screenshot.") }
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let id = UUID().uuidString
        var details: [String: Any] = ["url": address, "at": (Date().timeIntervalSince1970 * 1000).rounded()]
        for key in ["title", "kind", "note"] { details[key] = String((message[key] as? String ?? "").prefix(1000)) }
        try data.write(to: inbox.appendingPathComponent(id + ".jpg"), options: .atomic)
        // Written last: a .json file means the capture is complete.
        try JSONSerialization.data(withJSONObject: details).write(to: inbox.appendingPathComponent(id + ".json"), options: .atomic)
    }

    static func waiting() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: inbox.path)) ?? []).filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted()
    }

    static func capture(_ id: String) throws -> (image: Data, details: [String: Any]) {
        let details = try JSONSerialization.jsonObject(with: Data(contentsOf: inbox.appendingPathComponent(id + ".json"))) as? [String: Any] ?? [:]
        return (try Data(contentsOf: inbox.appendingPathComponent(id + ".jpg")), details)
    }

    static func clear(_ id: String) { for type in [".json", ".jpg"] { try? FileManager.default.removeItem(at: inbox.appendingPathComponent(id + type)) } }

    private static func isJSON(_ text: String) -> Bool {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) != nil
    }
}
