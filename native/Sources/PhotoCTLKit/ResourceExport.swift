import CryptoKit
import Darwin
import Foundation
import Photos
import PhotoCTLCore

/// Copy one of an asset's files into a descriptor the client opened.
///
/// The client creates the destination file and sends the open descriptor
/// with the request, so the host writes only into that file: it never opens
/// a path, and needs no access to the folder. The bytes stream from Photos
/// as they arrive and are hashed on the way. The library is not changed.
enum ResourceExport {
    struct Written {
        var resource: PHAssetResource
        var bytes: Int
        var sha256: String
    }

    /// The resource `role` names on this asset, or why there is none.
    static func resource(for asset: PHAsset, role: ExportRole) throws -> PHAssetResource {
        let resources = PHAssetResource.assetResources(for: asset)
        func first(_ types: [PHAssetResourceType]) -> PHAssetResource? {
            for type in types {
                if let match = resources.first(where: { $0.type == type }) { return match }
            }
            return nil
        }
        switch role {
        case .original:
            let order: [PHAssetResourceType]
            switch asset.mediaType {
            case .video: order = [.video, .photo, .audio]
            case .audio: order = [.audio, .video, .photo]
            default: order = [.photo, .alternatePhoto, .video, .audio]
            }
            if let match = first(order) { return match }
            throw PhotoCTLError.resourceUnavailable("This asset has no original file PhotoKit can read.")
        case .edited:
            guard asset.hasAdjustments else {
                throw PhotoCTLError.resourceUnavailable("This asset has no edits, so its original is the only version.")
            }
            let order: [PHAssetResourceType] = asset.mediaType == .video
                ? [.fullSizeVideo]
                : [.fullSizePhoto]
            if let match = first(order) { return match }
            throw PhotoCTLError.resourceUnavailable("Photos keeps no full-size render of this edit.")
        case .live:
            if let match = first([.pairedVideo]) { return match }
            throw PhotoCTLError.resourceUnavailable("This asset is not a Live Photo, so it has no Live Photo video.")
        case .raw:
            // The second original of a RAW+JPEG pair. When the original is
            // itself RAW, `original` is that file; naming it twice would
            // export it twice.
            if let match = first([.alternatePhoto]) { return match }
            throw PhotoCTLError.resourceUnavailable("This asset has no RAW companion. If its original is RAW, export --resource original.")
        }
    }

    /// Refuse anything but an empty regular file open for writing, so a
    /// confused client cannot aim the host at a pipe, a device, or a file
    /// that already holds data.
    static func checkDestination(_ descriptor: Int32) throws {
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size == 0 else {
            throw PhotoCTLError.exportFailed("The destination PhotoCTL received is not an empty file.")
        }
        let mode = fcntl(descriptor, F_GETFL) & O_ACCMODE
        guard mode == O_WRONLY || mode == O_RDWR else {
            throw PhotoCTLError.exportFailed("The destination PhotoCTL received is not open for writing.")
        }
    }

    /// Stream `resource` from Photos, hashing as it comes. With a
    /// descriptor the bytes are written to it; without one they are only
    /// hashed, which is how `duplicates --verify` compares originals.
    static func write(
        _ resource: PHAssetResource,
        allowNetwork: Bool,
        to descriptor: Int32?,
        reserve: TimeInterval = 0.5,
        cancelled: @escaping () -> Bool
    ) throws -> Written {
        if let descriptor { try checkDestination(descriptor) }
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = allowNetwork

        let lock = NSLock()
        var hasher = SHA256()
        var bytes = 0
        var writeFailure: String?
        // Set before a cancel. PhotoKit can still deliver a chunk after it,
        // and by then the caller may have closed the descriptor and the
        // number may belong to someone else's socket or file.
        var abandoned = false
        var completion: Error?
        let done = DispatchSemaphore(value: 0)
        let manager = PHAssetResourceManager.default()
        let requestID = manager.requestData(
            for: resource,
            options: options,
            dataReceivedHandler: { chunk in
                lock.lock()
                defer { lock.unlock() }
                guard writeFailure == nil, !abandoned else { return }
                if let descriptor, let failure = writeAll(descriptor, chunk) {
                    writeFailure = failure
                    return
                }
                hasher.update(data: chunk)
                bytes += chunk.count
            },
            completionHandler: { error in
                lock.lock()
                completion = error
                lock.unlock()
                done.signal()
            }
        )

        while done.wait(timeout: .now() + 0.1) == .timedOut {
            lock.lock()
            let failed = writeFailure != nil
            lock.unlock()
            let outOfTime = (HostDeadline.remaining() ?? .infinity) <= reserve
            if failed || outOfTime || cancelled() {
                lock.lock()
                abandoned = true
                lock.unlock()
                manager.cancelDataRequest(requestID)
                if failed { break }
                if outOfTime {
                    throw PhotoCTLError.deadlineExceeded(
                        "The export ran out of time before Photos finished. Pass a longer --timeout."
                    )
                }
                throw PhotoCTLError.exportCancelled
            }
        }

        lock.lock()
        defer { lock.unlock() }
        if let writeFailure {
            throw PhotoCTLError.exportFailed("Could not write the file: \(writeFailure).")
        }
        if let completion {
            let error = completion as NSError
            if error.domain == PHPhotosErrorDomain, error.code == PHPhotosError.Code.networkAccessRequired.rawValue {
                throw PhotoCTLError.cloudOnly("This file is in iCloud, not on this Mac. Pass --icloud to download it.")
            }
            throw PhotoCTLError.exportFailed(PreviewJPEG.reason(for: error, allowNetwork: allowNetwork))
        }
        // Photos can finish without an error and without a byte. That is not
        // a file, and an empty one must not pass for a successful export or
        // for a file the asset does not have.
        guard bytes > 0 else {
            throw PhotoCTLError.exportFailed("Photos returned no data for this file.")
        }
        if let descriptor, fsync(descriptor) != 0 {
            throw PhotoCTLError.exportFailed("Could not flush the file: \(String(cString: strerror(errno))).")
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return Written(resource: resource, bytes: bytes, sha256: digest)
    }

    /// Nil on success, or what went wrong.
    private static func writeAll(_ descriptor: Int32, _ data: Data) -> String? {
        data.withUnsafeBytes { raw -> String? in
            guard let base = raw.baseAddress else { return nil }
            var written = 0
            while written < raw.count {
                let result = Darwin.write(descriptor, base.advanced(by: written), raw.count - written)
                if result < 0 {
                    if errno == EINTR { continue }
                    return String(cString: strerror(errno))
                }
                written += result
            }
            return nil
        }
    }
}
