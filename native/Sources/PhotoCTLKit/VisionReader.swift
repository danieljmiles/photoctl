import CoreGraphics
import Foundation
import Photos
import PhotoCTLCore
import Vision

/// Text and labels read from an asset's image by Vision, on this Mac.
///
/// This is not Photos' own index. Photos keeps the text and scene labels it
/// found in its database, and public PhotoKit does not publish them, so
/// PhotoCTL reads the image itself when a query asks. That costs time, so a
/// page reads at most `maxImagesPerCall` images and the cursor goes on from
/// there.
public enum VisionReader {
    public static let maxImagesPerCall = 100
    /// Large enough for screenshot text to stay legible.
    static let pixelSize = 1600
    /// The share of the classifier's confidence a label needs to count.
    static let labelConfidence: Float = 0.3

    public struct Reading: Sendable, Equatable {
        public var text: String
        public var labels: [String]

        public init(text: String, labels: [String]) {
            self.text = text
            self.labels = labels
        }

        /// True when every requested part matches: the text appears in what
        /// Vision read, and the label is one it gave.
        public func matches(text wanted: String?, label: String?) -> Bool {
            if let wanted, !SearchText.contains(text, query: wanted) { return false }
            if let label {
                let target = VisionReader.normalizeLabel(label)
                if !labels.contains(where: { VisionReader.normalizeLabel($0) == target }) { return false }
            }
            return true
        }
    }

    /// Vision names labels in snake case (`ice_cream`); people type spaces.
    static func normalizeLabel(_ label: String) -> String {
        SearchText.normalize(label.replacingOccurrences(of: "_", with: " "))
    }

    /// Nil when there was no image to read: the original is only in iCloud
    /// and the network was not allowed, or Photos gave nothing back. Such an
    /// asset is unreadable, not a miss.
    static func read(_ asset: PHAsset, text: Bool, labels: Bool, allowNetwork: Bool) -> Reading? {
        // Leave the page its reserve to answer in (LivePhotoLibrary keeps 6
        // seconds for Vision), or one slow download loses the whole page.
        let wait = min(30, max(1, (HostDeadline.remaining() ?? 36) - 6))
        guard let image = try? ImageLoader.cgImage(
            for: asset,
            maxPixelSize: pixelSize,
            allowNetwork: allowNetwork,
            wait: wait
        ) else {
            return nil
        }
        return read(image, text: text, labels: labels)
    }

    static func read(_ image: CGImage, text: Bool, labels: Bool) -> Reading? {
        let recognize = VNRecognizeTextRequest()
        recognize.recognitionLevel = .accurate
        recognize.usesLanguageCorrection = true
        recognize.automaticallyDetectsLanguage = true
        let classify = VNClassifyImageRequest()
        var requests: [VNRequest] = []
        if text { requests.append(recognize) }
        if labels { requests.append(classify) }
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform(requests)
        } catch {
            return nil
        }
        let lines = text
            ? (recognize.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            : []
        let names = labels
            ? (classify.results ?? []).filter { $0.confidence >= labelConfidence }.map(\.identifier)
            : []
        return Reading(text: lines.joined(separator: "\n"), labels: names)
    }
}
