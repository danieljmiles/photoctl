import Foundation
import Photos
import Testing
@testable import PhotoCTLKit

final class PhotoKitProbeBox: NSObject {
    @objc var isLocallyAvailable: Bool
    @objc var isInCloud: Bool
    @objc var fileSize: Int

    init(isLocallyAvailable: Bool = true, isInCloud: Bool = false, fileSize: Int = 2048) {
        self.isLocallyAvailable = isLocallyAvailable
        self.isInCloud = isInCloud
        self.fileSize = fileSize
    }
}

struct PhotoKitMapperTests {
    @Test func unknownKeysDoNotAbort() {
        let object = NSObject()
        #expect(SafeKVC.bool(object, PhotoKitPrivateKey.isLocallyAvailable) == nil)
        #expect(SafeKVC.bool(object, PhotoKitPrivateKey.isInCloud) == nil)
        #expect(SafeKVC.int(object, PhotoKitPrivateKey.fileSize) == nil)
        #expect(SafeKVC.value(object, "noSuchPrivatePhotoKitKey") == nil)
        #expect(SafeKVC.value(object, "hasAdjustments") == nil)
    }

    @Test func allowlistedGettersReadRealProperties() {
        let box = PhotoKitProbeBox(isLocallyAvailable: false, isInCloud: true, fileSize: 4096)
        #expect(SafeKVC.bool(box, PhotoKitPrivateKey.isLocallyAvailable) == false)
        #expect(SafeKVC.bool(box, PhotoKitPrivateKey.isInCloud) == true)
        #expect(SafeKVC.int(box, PhotoKitPrivateKey.fileSize) == 4096)
        #expect(SafeKVC.bool(box, "missingFlag") == nil)
    }

    @Test func availabilityUsesResourceProbesBeforeSourceType() {
        let local = PhotoKitMappers.ResourceProbe(locallyAvailable: true, inCloud: false)
        #expect(
            PhotoKitMappers.availability(probes: [local], cloudShared: true)
                == PhotoKitMappers.Availability(locallyAvailable: true, inCloud: false)
        )

        let icloud = PhotoKitMappers.ResourceProbe(locallyAvailable: false, inCloud: true)
        #expect(
            PhotoKitMappers.availability(probes: [icloud], cloudShared: false)
                == PhotoKitMappers.Availability(locallyAvailable: false, inCloud: true)
        )

        let downloaded = PhotoKitMappers.ResourceProbe(locallyAvailable: true, inCloud: true)
        #expect(
            PhotoKitMappers.availability(probes: [downloaded], cloudShared: false)
                == PhotoKitMappers.Availability(locallyAvailable: true, inCloud: true)
        )
    }

    @Test func availabilityFallsBackToSourceTypeWhenProbesAreNil() {
        let empty = PhotoKitMappers.ResourceProbe(locallyAvailable: nil, inCloud: nil)
        #expect(
            PhotoKitMappers.availability(probes: [empty], cloudShared: false)
                == PhotoKitMappers.Availability(locallyAvailable: true, inCloud: false)
        )
        #expect(
            PhotoKitMappers.availability(probes: [], cloudShared: true)
                == PhotoKitMappers.Availability(locallyAvailable: false, inCloud: true)
        )
        #expect(
            PhotoKitMappers.availability(probes: [empty], cloudShared: true)
                == PhotoKitMappers.Availability(locallyAvailable: false, inCloud: true)
        )
    }

    /// Photos refused to preview all five photos `--local` listed whose
    /// original was on the Mac and whose edited render was only in iCloud.
    @Test func theEditedRenderDecidesWhetherAnAssetCanBeShown() {
        let here = PhotoKitMappers.ResourceProbe(locallyAvailable: true, inCloud: true)
        let away = PhotoKitMappers.ResourceProbe(locallyAvailable: false, inCloud: true)
        let notUploaded = PhotoKitMappers.ResourceProbe(locallyAvailable: true, inCloud: false)
        func shown(_ files: [(type: PHAssetResourceType, probe: PhotoKitMappers.ResourceProbe)]) -> PhotoKitMappers.Availability {
            PhotoKitMappers.availability(files: files, cloudShared: false)
        }
        #expect(shown([(.photo, here), (.fullSizePhoto, away)]) == .init(locallyAvailable: false, inCloud: true))
        #expect(shown([(.photo, away), (.fullSizePhoto, here)]) == .init(locallyAvailable: true, inCloud: true))
        #expect(shown([(.video, here), (.fullSizeVideo, away)]) == .init(locallyAvailable: false, inCloud: true))
        // Not edited: the original decides. A new edit's original can be in iCloud before its render is.
        #expect(shown([(.photo, here)]) == .init(locallyAvailable: true, inCloud: true))
        #expect(shown([(.photo, away), (.fullSizePhoto, notUploaded)]) == .init(locallyAvailable: true, inCloud: true))
    }

    @Test func inCloudFalseImpliesLocalWhenLocalProbeMissing() {
        let remoteUnknown = PhotoKitMappers.ResourceProbe(locallyAvailable: nil, inCloud: false)
        #expect(
            PhotoKitMappers.availability(probes: [remoteUnknown], cloudShared: false)
                == PhotoKitMappers.Availability(locallyAvailable: true, inCloud: false)
        )
    }
}
