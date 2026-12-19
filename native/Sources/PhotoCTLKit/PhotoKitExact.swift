import Photos
import PhotoCTLCore

/// Exact PhotoKit identifier fetches. `withLocalIdentifiers` can return a
/// neighbor asset when only one half of `UUID/L0/001` matches.
enum PhotoKitExact {
    static func asset(forLocalIdentifier token: String) -> PHAsset? {
        guard PhotoKitIdentifiers.looksLikeLocalIdentifier(token) else { return nil }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: [token], options: nil).firstObject
        guard let fetched, PhotoKitIdentifiers.acceptedLocalIdentifier(requested: token, fetched: fetched.localIdentifier) != nil else {
            return nil
        }
        return fetched
    }

    static func album(forLocalIdentifier token: String) -> PHAssetCollection? {
        guard PhotoKitIdentifiers.looksLikeLocalIdentifier(token) else { return nil }
        let fetched = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [token], options: nil).firstObject
        guard let fetched, PhotoKitIdentifiers.acceptedLocalIdentifier(requested: token, fetched: fetched.localIdentifier) != nil else {
            return nil
        }
        return fetched
    }

    static func folder(forLocalIdentifier token: String) -> PHCollectionList? {
        guard PhotoKitIdentifiers.looksLikeLocalIdentifier(token) else { return nil }
        let fetched = PHCollectionList.fetchCollectionLists(withLocalIdentifiers: [token], options: nil).firstObject
        guard let fetched, PhotoKitIdentifiers.acceptedLocalIdentifier(requested: token, fetched: fetched.localIdentifier) != nil else {
            return nil
        }
        return fetched
    }
}
