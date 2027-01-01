import AppKit
import Vision

/// Screenshots you took with Capture or dropped in: keeps the pictures and reads their text on this Mac.
@MainActor
enum Shots {
    static let folder = Store.folder.appendingPathComponent("Screenshots", isDirectory: true)
    private static let linkLog = Store.folder.deletingLastPathComponent().appendingPathComponent("LinkLog", isDirectory: true)
    struct Problem: LocalizedError { let errorDescription: String? }

    /// A name from data is only ever a file directly inside the folder.
    static func url(_ file: String) throws -> URL {
        guard !file.isEmpty, file == (file as NSString).lastPathComponent, !file.hasPrefix(".") else { throw CocoaError(.fileReadInvalidFileName) }
        return folder.appendingPathComponent(file)
    }

    /// Saves a picture and returns what the page needs to make sense of it (see `parse` in Web/shots.js).
    static func add(_ data: Data, id: String = UUID().uuidString, details: [String: Any] = [:]) async throws -> [String: Any] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let type = CGImageSourceGetType(source) as String? else { throw Problem(errorDescription: "That file isn’t a picture Job Trail can read.") }
        let file = id + (type == "public.jpeg" ? ".jpg" : type == "public.png" ? ".png" : ".img")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: url(file), options: .atomic)
        var out = try await read(file)
        out["id"] = id
        out["at"] = (Date().timeIntervalSince1970 * 1000).rounded()
        return out.merging(details) { $1 }
    }

    static func read(_ file: String) async throws -> [String: Any] {
        let found = try await recognise(url(file))
        var out: [String: Any] = ["file": file, "width": found.width, "height": found.height, "lines": found.lines.map { [$0.text, $0.box.minX, 1 - $0.box.maxY, $0.box.width, $0.box.height] as [Any] }]
        if let problem = found.problem { out["problem"] = problem }
        return out
    }

    private struct Found: Sendable {
        var width = 0, height = 0, lines: [(text: String, box: CGRect)] = [], problem: String?
    }

    private static func recognise(_ url: URL) async throws -> Found {
        try await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw Problem(errorDescription: "The screenshot couldn’t be opened.") }
            var found = Found(width: image.width, height: image.height)
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            do {
                try VNImageRequestHandler(cgImage: image).perform([request])
                found.lines = (request.results ?? []).compactMap { line in line.topCandidates(1).first.map { ($0.string, line.boundingBox) } } // measured from the bottom left
            } catch { found.problem = "Text couldn’t be read: \(error.localizedDescription)" } // the picture is still kept
            return found
        }.value
    }

    static func jpeg(_ file: String, size: Int) throws -> Data {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: size]
        guard let source = CGImageSourceCreateWithURL(try url(file) as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else { throw Problem(errorDescription: "The screenshot’s picture is missing.") }
        return data
    }

    static func remove(_ file: String) throws { try? FileManager.default.removeItem(at: url(file)) }

    /// A picture you copied, for example with Control-Shift-Command-4.
    static func copied() -> Data? {
        let board = NSPasteboard.general
        return board.data(forType: .png) ?? board.data(forType: .tiff)
    }

    // MARK: Groq

    /// Sends what the page prepared, adding the picture and your key. Refuses unless you switched Groq on.
    static func ask(_ request: String, picture: String?) async throws -> [String: Any] {
        guard Option.groq.isOn, let key = Keychain.read("groq") else { throw Problem(errorDescription: "Add a Groq key in Settings and switch it on first.") }
        guard var body = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any] else { throw CocoaError(.coderInvalidValue) }
        if let picture, var messages = body["messages"] as? [[String: Any]], var content = messages.last?["content"] as? [[String: Any]] {
            content.append(["type": "image_url", "image_url": ["url": "data:image/jpeg;base64," + (try jpeg(picture, size: 2000)).base64EncodedString()]])
            messages[messages.count - 1]["content"] = content
            body["messages"] = messages
        }
        var call = URLRequest(url: URL(string: "https://api.groq.com/openai/v1/chat/completions")!, timeoutInterval: 90)
        call.httpMethod = "POST"
        call.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        call.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await URLSession.shared.data(for: call)
            let http = response as? HTTPURLResponse
            return ["status": http?.statusCode ?? 0, "retryAfter": http?.value(forHTTPHeaderField: "retry-after") ?? "", "body": String(decoding: data, as: UTF8.self)]
        } catch is URLError { return ["status": 0, "retryAfter": "", "body": ""] }
    }

    // MARK: LinkLog

    static var hasLinkLog: Bool { FileManager.default.fileExists(atPath: linkLog.appendingPathComponent("library.json").path) }

    /// Copies LinkLog's pictures and returns its lists. LinkLog's own files aren't changed.
    static func fromLinkLog() throws -> [String: Any] {
        func text(_ name: String) throws -> Any {
            let file = linkLog.appendingPathComponent(name)
            return FileManager.default.fileExists(atPath: file.path) ? try String(contentsOf: file, encoding: .utf8) : NSNull()
        }
        let out = ["library": try text("library.json"), "people": try text("people.json"), "sectors": try text("sectors.json")]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for picture in (try? FileManager.default.contentsOfDirectory(at: linkLog.appendingPathComponent("Screenshots"), includingPropertiesForKeys: nil)) ?? [] where !picture.lastPathComponent.hasPrefix(".") {
            let copy = folder.appendingPathComponent(picture.lastPathComponent)
            if !FileManager.default.fileExists(atPath: copy.path) { try FileManager.default.copyItem(at: picture, to: copy) }
        }
        return out
    }
}
