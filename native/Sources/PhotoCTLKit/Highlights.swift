import CoreGraphics
import PhotoCTLCore

/// Where an edit burnt out light that the photo still had detail in, such as a
/// pale dress. Easy to miss in a preview, and paper shows it as a blank patch.
struct Highlights {
    /// The longest side of what is compared: large enough for a dress in a
    /// group photo, too small for the glints that are meant to be white.
    static let side = 512
    /// Less than this much of the photo is not worth a word. This and the levels
    /// below left 19 of 26 finished edits alone, and found a pale dress in a group
    /// photo once it was a third of a stop too bright.
    static let least = 0.005
    /// Brightest and darkest of red, green, and blue, 0...255.
    private static let burnt: (bright: UInt8, dark: UInt8) = (253, 245)
    /// A place had detail when its darkest was this much lower, and not white.
    private static let detail = 12, white = 235

    /// How much of the photo, 0...1, and the middle of the part of it that lost most.
    static func lost(from before: CGImage, to after: CGImage) -> (coverage: Double, middle: [Double])? {
        let (width, height) = (after.width, after.height), cells = 8
        guard width >= cells, height >= cells, let old = pixels(before, width, height), let new = pixels(after, width, height) else { return nil }
        var counts = [Int](repeating: 0, count: cells * cells), total = 0
        for index in 0..<width * height {
            let at = index * 4, now = new[at..<at + 3], was = old[at..<at + 3].min()!
            guard now.max()! >= burnt.bright, now.min()! >= burnt.dark, was <= white, Int(was) + detail <= Int(now.min()!) else { continue }
            total += 1
            counts[index / width * cells / height * cells + index % width * cells / width] += 1
        }
        let coverage = Double(total) / Double(width * height)
        guard coverage >= least, let most = counts.indices.max(by: { counts[$0] < counts[$1] }) else { return nil }
        return (coverage, [most % cells, most / cells].map { (Double($0) + 0.5) / Double(cells) })
    }

    static func pixels(_ image: CGImage, _ width: Int, _ height: Int) -> [UInt8]? {
        var values = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = values.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.displayP3), let context = CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? values : nil
    }
}
