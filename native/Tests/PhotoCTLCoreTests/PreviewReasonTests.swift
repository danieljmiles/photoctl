import Foundation
import Photos
import Testing
import PhotoCTLKit

struct PreviewReasonTests {
    /// Photos' own text for an original that is only in iCloud is "The
    /// operation couldn't be completed. (PHPhotosErrorDomain error 3164.)",
    /// so a caller never learned that --icloud would fix it.
    @Test func anOriginalOnlyInICloudNamesTheFlag() {
        let error = NSError(domain: PHPhotosErrorDomain, code: PHPhotosError.Code.networkAccessRequired.rawValue)
        #expect(
            PreviewJPEG.reason(for: error, allowNetwork: false)
                == "The original is in iCloud, not on this Mac. Use --icloud to download it."
        )
        #expect(!PreviewJPEG.reason(for: error, allowNetwork: true).contains("--icloud"))
    }

    @Test func aFailedDownloadSaysSo() {
        let error = NSError(domain: PHPhotosErrorDomain, code: PHPhotosError.Code.networkError.rawValue)
        #expect(
            PreviewJPEG.reason(for: error, allowNetwork: true)
                == "Photos could not reach iCloud to download the original."
        )
    }

    @Test func anyOtherErrorKeepsItsOwnText() {
        let error = NSError(
            domain: NSCocoaErrorDomain,
            code: 4,
            userInfo: [NSLocalizedDescriptionKey: "The file does not exist."]
        )
        #expect(PreviewJPEG.reason(for: error, allowNetwork: false) == "The file does not exist.")
    }
}
