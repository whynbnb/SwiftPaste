import AppKit
import ImageIO
import Vision

/// On-demand OCR for image clips. Everything runs off the main actor and
/// nothing is cached, so the feature adds no resident memory.
enum ImageTextRecognizer {
    /// Recognizes text in the image at `url`, returning lines top-to-bottom.
    /// Returns nil when the image is unreadable or contains no text.
    static func text(fromImageAt url: URL) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let text = autoreleasepool { recognize(url: url) }
                continuation.resume(returning: text)
            }
        }
    }

    private static func recognize(url: URL) -> String? {
        guard let image = downsampledImage(at: url) else { return nil }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return nil
        }

        guard let observations = request.results, !observations.isEmpty else { return nil }

        let lines = observations
            .sorted { lhs, rhs in
                // Vision boxes are bottom-left based: read top to bottom, then
                // left to right on the same line.
                let vertical = lhs.boundingBox.midY - rhs.boundingBox.midY
                if abs(vertical) > 0.002 { return vertical > 0 }
                return lhs.boundingBox.minX < rhs.boundingBox.minX
            }
            .compactMap { $0.topCandidates(1).first?.string }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: "\n")
    }

    /// Caps the decode size so a huge screenshot can't spike memory; 4096 px
    /// keeps normal UI text sharp while bounding the bitmap to a few tens of MB.
    private static func downsampledImage(at url: URL, maxPixel: CGFloat = 4096) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
