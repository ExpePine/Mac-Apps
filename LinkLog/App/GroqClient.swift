import AppKit
import Foundation

enum GroqClient {
    static func read(image: URL, capture: Capture, model: String, key: String,
                     myName: String, options: [Facet: [String]]) async throws -> Reading {
        var request = URLRequest(url: GroqReader.endpoint, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try GroqReader.body(jpeg: smallJPEG(image), model: model, pageTitle: capture.pageTitle,
                                               url: capture.url, kind: capture.kindChosen ? capture.kind : nil,
                                               myName: myName, options: options)
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        return try GroqReader.reading(status: http?.statusCode ?? 0,
                                      retryAfter: http?.value(forHTTPHeaderField: "retry-after"), data: data)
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
