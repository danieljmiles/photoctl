import Photos
import PhotoCTLCore
import PhotoCTLObjC

public enum CloudIdentifiers {
    public static func mappingsAvailable(library: PHPhotoLibrary = .shared()) -> Bool {
        PhotoCTLSafeCloudIdentifierMappingsAvailable(library)
    }

    public static func string(for localIdentifier: String, library: PHPhotoLibrary = .shared()) -> String? {
        strings(for: [localIdentifier], library: library)[localIdentifier]
    }

    public static func strings(for localIdentifiers: [String], library: PHPhotoLibrary = .shared()) -> [String: String] {
        let valid = localIdentifiers.filter(PhotoKitIdentifiers.looksLikeLocalIdentifier)
        guard !valid.isEmpty else { return [:] }
        return PhotoCTLSafeCloudIdentifiers(library, valid)
    }

    public static func localIdentifier(forCloud token: String, library: PHPhotoLibrary = .shared()) -> String? {
        guard PhotoKitIdentifiers.looksLikeCloudToken(token) else { return nil }
        return PhotoCTLSafeLocalIdentifierForCloudToken(library, token)
    }
}
