import Foundation
import Testing
import PhotoCTLCore

struct SearchTokenTests {
    @Test func digitsAreTheStableID() {
        #expect(SearchToken.classify("769") == .numericID(769))
        #expect(SearchToken.classify("  769  ") == .numericID(769))
        #expect(SearchToken.classify("769").lookupToken == "769")
        #expect(SearchToken.classify("769").namesOneAsset)
    }

    @Test func photosLocalIdentifiersAreRecognised() {
        let local = "0A1B2C3D-1111-4222-8333-444455556666/L0/001"
        #expect(SearchToken.classify(local) == .localIdentifier(local))
        #expect(SearchToken.classify(local).namesOneAsset)
    }

    @Test func everythingElseIsText() {
        #expect(SearchToken.classify("Wallpapers") == .text("Wallpapers"))
        #expect(SearchToken.classify("IMG_1069.JPG") == .text("IMG_1069.JPG"))
        #expect(!SearchToken.classify("Wallpapers").namesOneAsset)
        // A cloud identifier has no shape of its own, so it lands in `text`.
        // The caller resolves it once, before the scan, not per asset.
        let cloud = "0A1B2C3D-1111-4222-8333-444455556666:001:ExampleCloudIdentifier0000000"
        #expect(SearchToken.classify(cloud) == .text(cloud))
    }
}
