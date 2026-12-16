import CoreGraphics
import Foundation
import Vision

/// On-device Apple Silicon OCR using macOS Vision (`VNRecognizeTextRequest`).
/// Discovers clickable text labels, links, buttons, tabs, and chat items inside websites,
/// Electron apps, and custom canvases where Accessibility trees are incomplete.
public enum VisionOCRService {
    public struct RecognizedTextItem: Equatable, Sendable {
        public let text: String
        public let normalizedCenter: NormalizedPoint
        public let normalizedRect: CGRect
        public let confidence: Float

        public init(text: String, normalizedCenter: NormalizedPoint, normalizedRect: CGRect, confidence: Float) {
            self.text = text
            self.normalizedCenter = normalizedCenter
            self.normalizedRect = normalizedRect
            self.confidence = confidence
        }
    }

    public static func recognizeText(in image: CGImage, maxItems: Int = 140) -> [RecognizedTextItem] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.008

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let observations = request.results else { return [] }

        var items: [RecognizedTextItem] = []
        for obs in observations {
            guard let candidate = obs.topCandidates(1).first else { continue }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let isSingleDigit = text.count == 1 && text.allSatisfy(\.isNumber)
            guard (text.count >= 2 || isSingleDigit), text.count <= 64, candidate.confidence >= 0.40 else { continue }

            // Vision boundingBox uses bottom-left origin in 0..1; convert to top-left 0..1000
            let bbox = obs.boundingBox
            let x = bbox.minX * 1000.0
            let y = (1.0 - bbox.maxY) * 1000.0
            let w = bbox.width * 1000.0
            let h = bbox.height * 1000.0

            // Skip macOS top system menu bar strip (top ~2.4%) and overly tiny/huge noise
            guard y >= 24.0, w >= 5.0, h >= 6.0, w <= 700.0 else { continue }

            let rect = CGRect(x: x, y: y, width: w, height: h)
            let center = NormalizedPoint(x: rect.midX, y: rect.midY)
            items.append(RecognizedTextItem(
                text: text,
                normalizedCenter: center,
                normalizedRect: rect,
                confidence: candidate.confidence
            ))
        }

        // Keep highest-confidence / cleanest items bounded
        return Array(items.prefix(maxItems))
    }
}
