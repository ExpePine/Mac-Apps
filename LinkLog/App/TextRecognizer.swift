import Foundation
import Vision

/// Reads text from a screenshot with Apple's Vision framework, on this Mac.
enum TextRecognizer {
    static func lines(in image: URL) async throws -> [TextLine] {
        try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            try VNImageRequestHandler(url: image, options: [:]).perform([request])
            return (request.results ?? []).compactMap { observation -> TextLine? in
                guard let text = observation.topCandidates(1).first?.string else { return nil }
                let box = observation.boundingBox // origin is bottom left
                return TextLine(text: text, x: Double(box.minX), y: Double(1 - box.maxY),
                                width: Double(box.width), height: Double(box.height))
            }
            .sorted { $0.y < $1.y }
        }.value
    }
}
