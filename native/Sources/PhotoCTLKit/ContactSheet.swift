import AppKit
import CoreGraphics
import Foundation
import Photos
import PhotoCTLCore
import Vision

/// Many photos in one small picture, each with its id underneath, so an AI
/// app can choose between them in one look instead of one call per photo.
enum ContactSheet {
    static let columns = 4
    static let maxPhotos = 24
    /// Up to this many are there to be compared, and get their faces drawn larger.
    static let compared = 4
    private static let gap = 8

    struct Tile: @unchecked Sendable {
        var label: String
        var image: CGImage?
        var look: VNFeaturePrintObservation?
        /// Already the size it is shown at: faces below a photo take room of their own.
        var isDrawn = false
    }

    static func cell(width: Int, count: Int) -> Int {
        let across = min(max(count, 1), columns)
        return max((width - gap * (across - 1)) / across, 16)
    }

    /// Rows in the order given, each as tall as its tallest photo.
    static func draw(_ tiles: [Tile], width: Int) throws -> CGImage {
        let cell = cell(width: width, count: tiles.count), text = max(cell / 13, 11), strip = text * 3 / 2
        let rows = stride(from: 0, to: tiles.count, by: columns).map { Array(tiles[$0..<min($0 + columns, tiles.count)]) }
        func size(_ tile: Tile) -> CGSize {
            guard let image = tile.image else { return CGSize(width: cell, height: cell / 2) }
            if tile.isDrawn { return CGSize(width: image.width, height: image.height) }
            let scale = CGFloat(cell) / CGFloat(max(image.width, image.height, 1))
            return CGSize(width: (CGFloat(image.width) * scale).rounded(), height: (CGFloat(image.height) * scale).rounded())
        }
        let heights = rows.map { Int($0.map { size($0).height }.max() ?? 0) + strip }
        let height = heights.reduce(0, +) + gap * max(rows.count - 1, 0)
        guard height > 0, let space = CGColorSpace(name: CGColorSpace.displayP3),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { throw PhotoCTLError.previewUnavailable("Could not draw the photos.") }
        context.interpolationQuality = .high
        context.setFillColor(gray: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        let look: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: CGFloat(text), weight: .semibold),
            .foregroundColor: NSColor.white, .paragraphStyle: style,
        ]
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        var top = height
        for (row, tall) in zip(rows, heights) {
            for (column, tile) in row.enumerated() {
                let left = column * (cell + gap), size = size(tile)
                let frame = CGRect(
                    x: CGFloat(left) + ((CGFloat(cell) - size.width) / 2).rounded(),
                    y: CGFloat(top - tall + strip), width: size.width, height: size.height
                )
                if let image = tile.image {
                    context.draw(image, in: frame)
                } else {
                    context.setFillColor(gray: 0.25, alpha: 1)
                    context.fill(frame)
                }
                tile.label.draw(in: CGRect(x: left, y: top - tall, width: cell, height: strip), withAttributes: look)
            }
            top -= tall + gap
        }
        guard let sheet = context.makeImage() else { throw PhotoCTLError.previewUnavailable("Could not draw the photos.") }
        return sheet
    }

    /// Reads the photos side by side: one at a time, a page of them took
    /// as long as asking for each.
    static func tiles(_ photos: [(label: String, asset: PHAsset?)], side: Int, allowNetwork: Bool, wait: TimeInterval) throws -> [Tile] {
        final class Results: @unchecked Sendable {
            let lock = NSLock()
            var tiles: [Tile]
            var failure: Error?
            init(_ tiles: [Tile]) { self.tiles = tiles }
        }
        let results = Results(photos.map { Tile(label: $0.label) })
        nonisolated(unsafe) let assets = photos.map(\.asset)
        DispatchQueue.concurrentPerform(iterations: assets.count) { index in
            guard let asset = assets[index] else { return }
            do {
                let comparing = (2...compared).contains(assets.count)
                var image = try image(of: asset, side: comparing ? max(side, CloseUps.sourceSide) : side, allowNetwork: allowNetwork, wait: wait)
                let look = assets.count > compared ? Similar.print(image) : nil
                let drawn = comparing ? try closeUps(image, side: side) : nil
                image = drawn ?? image
                results.lock.withLock {
                    results.tiles[index].image = image
                    results.tiles[index].look = look
                    results.tiles[index].isDrawn = drawn != nil
                    if isBlurry(image, side: side) { results.tiles[index].label += " small copy" }
                }
            } catch {
                let reason = (error as? PhotoCTLError)?.message.contains("iCloud") == true ? "in iCloud" : "no preview"
                results.lock.withLock {
                    results.tiles[index].label += " " + reason
                    results.failure = results.failure ?? error
                }
            }
        }
        if let failure = results.failure, results.tiles.allSatisfy({ $0.image == nil }) { throw failure }
        return results.tiles
    }

    /// The photo as large as its place with its small faces below it, or nil without any.
    private static func closeUps(_ photo: CGImage, side: Int) throws -> CGImage? {
        let scale = CGFloat(side) / CGFloat(max(photo.width, photo.height))
        let size = CGSize(width: (CGFloat(photo.width) * scale).rounded(), height: (CGFloat(photo.height) * scale).rounded())
        let faces = scale < 1 ? CloseUps.chosen(CloseUps.find(in: photo), in: size) : []
        guard !faces.isEmpty, let small = CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        small.interpolationQuality = .high
        small.draw(photo, in: CGRect(origin: .zero, size: size))
        guard let drawn = small.makeImage() else { return nil }
        return try CloseUps.below(drawn, faces: faces, from: photo)
    }

    /// Whether a copy is too small for its place. When nothing better can be
    /// had, the label says so, or it would pass for a photo out of focus.
    static func isBlurry(_ image: CGImage, side: Int) -> Bool {
        max(image.width, image.height) * 4 < side * 3
    }

    /// The smallest effort that looks right at this size: the photo on this Mac,
    /// then the small copy Photos keeps, then one fetched from iCloud.
    private static func image(of asset: PHAsset, side: Int, allowNetwork: Bool, wait: TimeInterval) throws -> CGImage {
        func ask(network: Bool, wait: TimeInterval, fast: Bool = false) throws -> CGImage {
            if let image = try ImageLoader.cgImage(for: asset, maxPixelSize: side, allowNetwork: network, wait: wait, fast: fast) { return image }
            throw PhotoCTLError.previewUnavailable("Photos did not return image data.")
        }
        do {
            return try ask(network: false, wait: wait)
        } catch {
            let small = try? ask(network: false, wait: min(wait, 5), fast: true)
            if let small, !isBlurry(small, side: side) { return small }
            if allowNetwork {
                do { return try ask(network: true, wait: PreviewJPEG.waitTime()) } catch { if small == nil { throw error } }
            }
            if let small { return small }
            throw error
        }
    }
}
