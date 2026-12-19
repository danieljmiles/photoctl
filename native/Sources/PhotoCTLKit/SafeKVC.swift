import Foundation
import PhotoCTLObjC

/// Allowlisted PhotoKit resource keys that are not in the public header.
/// Callers must not invent PHAsset keys here; local/cloud comes from resources.
enum PhotoKitPrivateKey {
    static let isLocallyAvailable = "isLocallyAvailable"
    static let locallyAvailable = "locallyAvailable"
    static let isInCloud = "isInCloud"
    static let fileSize = "fileSize"
}

/// Exception-safe Key-Value Coding for optional PhotoKit metadata.
///
/// `NSObject.value(forKey:)` raises `NSUnknownKeyException` for missing
/// private keys. Swift cannot catch that, and the Capability Host aborted
/// (SIGABRT) on every asset snapshot. All KVC goes through the Objective-C
/// `@try/@catch` shim (`PhotoCTLSafeValueForKey`).
enum SafeKVC {
    static func bool(_ object: NSObject, _ key: String) -> Bool? {
        let raw = PhotoCTLSafeValueForKey(object, key)
        if let value = raw as? Bool { return value }
        return (raw as? NSNumber)?.boolValue
    }

    static func int(_ object: NSObject, _ key: String) -> Int? {
        let raw = PhotoCTLSafeValueForKey(object, key)
        if let value = raw as? Int { return value }
        return (raw as? NSNumber)?.intValue
    }

    static func value(_ object: NSObject, _ key: String) -> Any? {
        PhotoCTLSafeValueForKey(object, key)
    }
}
