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

    private static func isJSON(_ text: String) -> Bool {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) != nil
    }
}
