import Foundation
import ObjectiveC
import Photos
import Testing
import PhotoCTLCore
@testable import PhotoCTLKit

struct LibraryAccessTests {
    private final class Found: PHFetchResult<PHObject>, @unchecked Sendable {
        let found: Int
        init(_ found: Int) { self.found = found; super.init() }
        override var count: Int { found }
    }

    /// With the library's drive unplugged, PhotoKit answered every fetch with
    /// nothing and no error, so `recent` said there were no photos. A library
    /// that has photos, is new and empty, or is limited must still be read.
    @Test(.serialized, arguments: [
        (PHAuthorizationStatus.authorized, 0, 0, "library_unavailable"),
        (.authorized, 0, 1, nil),
        (.authorized, 1, 0, nil),
        (.limited, 0, 0, nil),
    ] as [(PHAuthorizationStatus, Int, Int, String?)])
    func onlyALibraryThatDidNotOpenIsRefused(
        status: PHAuthorizationStatus, assets: Int, libraryAlbums: Int, code: String?
    ) throws {
        // Stand in for Photos: the grant, then the two fetches.
        let grant: @convention(block) (AnyObject, Int) -> Int = { _, _ in status.rawValue }
        let assetFetch: @convention(block) (AnyObject, AnyObject?) -> AnyObject = { _, _ in Found(assets) }
        let albumFetch: @convention(block) (AnyObject, Int, Int, AnyObject?) -> AnyObject = { _, _, _, _ in
            Found(libraryAlbums)
        }
        var restore: [() -> Void] = []
        defer { restore.forEach { $0() } }
        for (owner, selector, block): (AnyClass, Selector, Any) in [
            (PHPhotoLibrary.self, #selector(PHPhotoLibrary.authorizationStatus(for:)), grant as Any),
            (PHAsset.self, #selector(PHAsset.fetchAssets(with:) as (PHFetchOptions?) -> PHFetchResult<PHAsset>), assetFetch),
            (PHAssetCollection.self, #selector(PHAssetCollection.fetchAssetCollections(with:subtype:options:)), albumFetch),
        ] {
            let method = try #require(class_getClassMethod(owner, selector))
            let original = method_setImplementation(method, imp_implementationWithBlock(block))
            restore.append { method_setImplementation(method, original) }
        }
        var refused: String?
        do { _ = try PhotosLibraryAccess.requireRead() } catch { refused = (error as? PhotoCTLError)?.code }
        #expect(refused == code)
    }
}
