import AppKit
import Foundation

enum GroqClient {
    static func read(image: URL, capture: Capture, model: String, key: String,
                     myName: String, options: [Facet: [String]]) async throws -> Reading {
        let body = try GroqReader.body(jpeg: smallJPEG(image), model: model, pageTitle: capture.pageTitle,
                                       url: capture.url, kind: capture.kindChosen ? capture.kind : nil,
                                       myName: myName, options: options)
        let (status, retryAfter, data) = try await send(body, key: key)
        return try GroqReader.reading(status: status, retryAfter: retryAfter, data: data)
    }

    static func write(_ prompt: (system: String, user: String), model: String, key: String) async throws -> String {
        let (status, retryAfter, data) = try await send(GroqWriter.body(prompt, model: model), key: key)
        return try GroqReader.text(status: status, retryAfter: retryAfter, data: data)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func send(_ body: Data, key: String) async throws -> (Int, String?, Data) {
        var request = URLRequest(url: GroqReader.endpoint, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        return (http?.statusCode ?? 0, http?.value(forHTTPHeaderField: "retry-after"), data)
    }

    /// At most 2,000 pixels wide: still readable, and a much smaller upload than a full Retina screenshot.
    private static func smallJPEG(_ url: URL) throws -> Data {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 2000]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        else { throw LinkLogError.badImage }
        return jpeg
    }
}
