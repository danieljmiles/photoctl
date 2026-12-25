import Foundation
import CoreGraphics
import Testing
@testable import PhotoCTLKit

@Suite struct ContactSheetTests {
    private func photo(_ width: Int, _ height: Int) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    @Test func aRowIsAsTallAsItsTallestPhoto() throws {
        let cell = ContactSheet.cell(width: 1120, count: 5)
        #expect(cell == 274)
        let wide = ContactSheet.Tile(label: "1", image: photo(400, 200)), tall = ContactSheet.Tile(label: "2", image: photo(200, 400))
        let low = try ContactSheet.draw([wide, wide, wide, wide], width: 1120)
        let high = try ContactSheet.draw([wide, wide, wide, tall], width: 1120)
        #expect(low.width == 1120)
        #expect(high.height - low.height == 137)
        // A photo that could not be read still has its place and its label.
        #expect(try ContactSheet.draw([wide, wide, wide, wide, .init(label: "3 not found")], width: 1120).height > low.height)
    }

    @Test func aSmallCopyDrawnLargeIsNotTakenForAPhotoOutOfFocus() {
        #expect(ContactSheet.isBlurry(photo(90, 120), side: 274))
        #expect(ContactSheet.isBlurry(photo(270, 360), side: 512))
        #expect(!ContactSheet.isBlurry(photo(206, 274), side: 274))
        #expect(!ContactSheet.isBlurry(photo(384, 512), side: 512))
    }

    @Test func fewPhotosAreDrawnLarger() {
        #expect(ContactSheet.cell(width: 1120, count: 2) == 556)
        #expect(ContactSheet.cell(width: 1120, count: 24) == ContactSheet.cell(width: 1120, count: 4))
    }

    @Test func similarPhotosAreTakenCloseTogetherAndLookAlike() {
        let start = Date(timeIntervalSince1970: 0)
        let dates: [Date?] = [0, 5, 20, 5000, nil].map { $0.map(start.addingTimeInterval) }
        let alike: Set<[Int]> = [[0, 2], [2, 3], [3, 4]]
        #expect(Similar.groups(dates) { alike.contains([$0, $1]) ? 0.2 : 0.9 } == [[0, 2]])
        #expect(Similar.groups(dates) { _, _ in nil }.isEmpty)
        #expect(Similar.groups(dates) { _, _ in 0.1 } == [[0, 1, 2]])
    }
}
