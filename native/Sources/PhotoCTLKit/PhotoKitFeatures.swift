import Foundation
import Photos
import PhotoCTLCore
import PhotoCTLObjC

/// What this Mac's PhotoKit can answer, found by asking it.
///
/// A header says a property exists; only a fetch says whether PhotoKit will
/// sort or filter on it. An unsupported key in a predicate or a sort raises
/// an Objective-C exception, so every probe runs inside the exception shim
/// and a raise reads as "no".
public enum PhotoKitFeatures {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: MetadataSupport?

    /// Probed once per host process: the answer depends on the OS, which
    /// does not change while the host runs.
    public static func current() -> MetadataSupport {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        let probed = probe()
        cached = probed
        return probed
    }

    static func probe() -> MetadataSupport {
        var support = MetadataSupport()
        if #available(macOS 26, *) {
            support.addedDate = true
            support.addedDateSort = fetches(sortKey: "addedDate")
            support.addedDateFilter = fetches(predicate: NSPredicate(format: "addedDate >= %@", Date.distantPast as NSDate))
        }
        if #available(macOS 27, *) {
            support.extendedMetadata = true
            support.rating = true
        }
        return support
    }

    private static func fetches(sortKey: String) -> Bool {
        let options = PHFetchOptions()
        options.fetchLimit = 1
        options.sortDescriptors = [NSSortDescriptor(key: sortKey, ascending: false)]
        return tryFetch(options)
    }

    private static func fetches(predicate: NSPredicate) -> Bool {
        let options = PHFetchOptions()
        options.fetchLimit = 1
        options.predicate = predicate
        return tryFetch(options)
    }

    /// A fetch is lazy, so asking for the count is what makes PhotoKit
    /// read the predicate and the sort.
    private static func tryFetch(_ options: PHFetchOptions) -> Bool {
        let result = PhotoCTLPerformCatching {
            let fetched = PHAsset.fetchAssets(with: options)
            _ = fetched.firstObject
            return NSNumber(value: fetched.count)
        }
        return result != nil
    }
}
