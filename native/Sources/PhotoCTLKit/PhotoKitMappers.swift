import Foundation
import Photos
import PhotoCTLCore

enum PhotoKitMappers {
    struct ResourceProbe: Equatable, Sendable {
        var locallyAvailable: Bool?
        var inCloud: Bool?
    }

    struct Availability: Equatable, Sendable {
        var locallyAvailable: Bool
        var inCloud: Bool
    }

    static func albumRow(_ collection: PHAssetCollection, id: Int, cloudIdentifier: String?) -> AlbumRow {
        let estimated = collection.estimatedAssetCount
        return AlbumRow(
            id: id,
            localIdentifier: collection.localIdentifier,
            cloudIdentifier: cloudIdentifier,
            title: collection.localizedTitle ?? "",
            type: PhotoKitNames.albumType(of: collection),
            subtype: PhotoKitNames.albumSubtype(of: collection),
            assetCount: estimated == NSNotFound ? PHAsset.fetchAssets(in: collection, options: nil).count : estimated,
            startDate: DateParser.isoString(collection.startDate),
            endDate: DateParser.isoString(collection.endDate)
        )
    }

    static func folderRow(_ list: PHCollectionList, id: Int) -> FolderRow {
        let children = PHCollection.fetchCollections(in: list, options: nil)
        return FolderRow(
            id: id,
            localIdentifier: list.localIdentifier,
            title: list.localizedTitle ?? "",
            type: PhotoKitNames.folderType(of: list),
            childCount: children.count
        )
    }

    static func resourceRow(_ resource: PHAssetResource) -> ResourceRow {
        let width = resource.pixelWidth == 0 ? nil : resource.pixelWidth
        let height = resource.pixelHeight == 0 ? nil : resource.pixelHeight
        let place = probe(resource)
        return ResourceRow(
            type: PhotoKitNames.resourceType(resource.type),
            originalFilename: resource.originalFilename,
            uti: resource.uniformTypeIdentifier,
            pixelWidth: width,
            pixelHeight: height,
            fileSize: resourceByteSize(resource),
            inCloud: place.inCloud ?? false,
            locallyAvailable: place.locallyAvailable
        )
    }

    static func snapshot(
        for asset: PHAsset,
        id: Int,
        cloudIdentifier: String?,
        includeResources: Bool,
        extended: Bool = false
    ) -> AssetSnapshot {
        // Resource metadata answers local/cloud. Do not KVC private PHAsset keys.
        let catalog = PHAssetResource.assetResources(for: asset)
        let resolved = availability(resources: catalog, sourceType: asset.sourceType, mediaType: asset.mediaType)
        let listed = includeResources ? catalog : []
        let primary = preferredResource(catalog)
        let filenames = listed.map(\.originalFilename)
        let added = addedDate(of: asset)
        let metadata = extended ? extendedMetadata(of: asset) : nil
        let row = AssetRow(
            id: id,
            localIdentifier: asset.localIdentifier,
            cloudIdentifier: cloudIdentifier,
            mediaType: PhotoKitNames.mediaType(asset.mediaType),
            mediaSubtypes: PhotoKitNames.mediaSubtypes(asset.mediaSubtypes, resources: catalog),
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            duration: asset.mediaType == .image ? nil : asset.duration,
            creationDate: DateParser.isoString(asset.creationDate),
            modificationDate: DateParser.isoString(asset.modificationDate),
            favorite: asset.isFavorite,
            hidden: asset.isHidden,
            representsBurst: asset.representsBurst,
            burstIdentifier: asset.burstIdentifier,
            inCloud: resolved.inCloud,
            locallyAvailable: resolved.locallyAvailable,
            hasAdjustments: asset.hasAdjustments || catalog.contains { $0.type == .adjustmentData },
            sourceType: PhotoKitNames.sourceType(asset.sourceType),
            originalFilename: primary?.originalFilename,
            uti: primary?.uniformTypeIdentifier,
            addedDate: DateParser.isoString(added)
        )
        return AssetSnapshot(
            row: row,
            location: location(of: asset),
            playbackStyle: PhotoKitNames.playbackStyle(asset.playbackStyle),
            resourceFilenames: filenames,
            resources: listed.map(resourceRow),
            creationDate: asset.creationDate,
            modificationDate: asset.modificationDate,
            addedDate: added,
            caption: metadata?.caption,
            keywords: metadata?.keywords
        )
    }

    /// When the asset joined the library. PhotoKit publishes it from macOS 26.
    static func addedDate(of asset: PHAsset) -> Date? {
        if #available(macOS 26, *) {
            return asset.addedDate
        }
        return nil
    }

    /// Caption and keywords, macOS 27. Nil before it: unknown, not empty.
    static func extendedMetadata(of asset: PHAsset) -> (caption: String?, keywords: [String])? {
        if #available(macOS 27, *) {
            let metadata = asset.extendedMetadata
            let caption = metadata.caption?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (caption?.isEmpty == false ? caption : nil, metadata.keywords)
        }
        return nil
    }

    /// Star rating, 0 when unset, macOS 27.
    static func rating(of asset: PHAsset) -> Int? {
        if #available(macOS 27, *) {
            return asset.rating.rawValue
        }
        return nil
    }

    /// The date a fetch sorted by `sort` orders this asset by, read without
    /// building a snapshot.
    static func sortDate(of asset: PHAsset, by sort: AssetSort) -> Date? {
        switch sort {
        case .date: return asset.creationDate
        case .modified: return asset.modificationDate
        case .added: return addedDate(of: asset)
        }
    }

    static func location(of asset: PHAsset) -> LocationDTO? {
        guard let location = asset.location else { return nil }
        return LocationDTO(lat: location.coordinate.latitude, lon: location.coordinate.longitude)
    }

    static func fetchOptions(
        for query: AssetQuery,
        support: MetadataSupport = PhotoKitFeatures.current()
    ) -> PHFetchOptions {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: query.sort.photosKey, ascending: false)]
        options.includeHiddenAssets = query.includeHidden
        options.wantsIncrementalChangeDetails = false
        var parts: [NSPredicate] = []
        if let media = query.mediaType.photosRawValue {
            parts.append(NSPredicate(format: "mediaType == %d", media))
        }
        if let start = query.createdAfter {
            parts.append(NSPredicate(format: "creationDate >= %@", start as NSDate))
        }
        if let end = query.createdBefore {
            parts.append(NSPredicate(format: "creationDate <= %@", end as NSDate))
        }
        if let favorite = query.favorite {
            parts.append(NSPredicate(format: "isFavorite == %@", NSNumber(value: favorite)))
        }
        if query.hiddenOnly {
            parts.append(NSPredicate(format: "isHidden == YES"))
        }
        // Where PhotoKit cannot filter on the date added, the walk tests
        // each asset instead, and the scan budget applies.
        if support.addedDateFilter {
            if let start = query.addedAfter {
                parts.append(NSPredicate(format: "addedDate >= %@", start as NSDate))
            }
            if let end = query.addedBefore {
                parts.append(NSPredicate(format: "addedDate <= %@", end as NSDate))
            }
        }
        if parts.count == 1 {
            options.predicate = parts[0]
        } else if parts.count > 1 {
            options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: parts)
        }
        return options
    }

    /// Combine public resource probes with `PHAssetSourceType` when PhotoKit
    /// does not expose local/cloud on `PHAsset`.
    static func availability(probes: [ResourceProbe], cloudShared: Bool) -> Availability {
        let localHits = probes.compactMap(\.locallyAvailable)
        let cloudHits = probes.compactMap(\.inCloud)

        let locallyAvailable: Bool
        if !localHits.isEmpty {
            locallyAvailable = localHits.contains(true)
        } else if cloudHits.contains(false) {
            locallyAvailable = true
        } else if !cloudHits.isEmpty, cloudHits.allSatisfy({ $0 }) {
            locallyAvailable = false
        } else if cloudShared {
            locallyAvailable = false
        } else {
            locallyAvailable = true
        }

        let inCloud: Bool
        if cloudHits.contains(true) {
            inCloud = true
        } else if !cloudHits.isEmpty {
            inCloud = false
        } else if cloudShared {
            inCloud = true
        } else {
            inCloud = !locallyAvailable
        }

        return Availability(locallyAvailable: locallyAvailable, inCloud: inCloud)
    }

    /// Only the files that show the asset in its own medium count: the photo
    /// or its render for an image, the video or its render for a video. An
    /// edit's recipe (`adjustmentData`) is a few hundred bytes Photos always
    /// keeps on the Mac, and a video's edited still is a picture, not the
    /// video. Counting either made assets "local" whose original and render
    /// were both only in iCloud.
    static func availability(
        resources: [PHAssetResource],
        sourceType: PHAssetSourceType,
        mediaType: PHAssetMediaType
    ) -> Availability {
        let shown: Set<PHAssetResourceType>
        switch mediaType {
        case .video: shown = [.video, .fullSizeVideo]
        case .audio: shown = [.audio]
        default: shown = [.photo, .fullSizePhoto, .alternatePhoto, .photoProxy]
        }
        var media = resources.filter { shown.contains($0.type) }
        if media.isEmpty {
            media = resources.filter { !recipeTypes.contains($0.type) }
        }
        return availability(
            files: media.map { (type: $0.type, probe: probe($0)) },
            cloudShared: sourceType.contains(.typeCloudShared)
        )
    }

    /// Photos shows the edited render when there is one, and refuses without
    /// a download when only the original is on this Mac. So the render alone
    /// says whether an edited asset can be shown.
    static func availability(
        files: [(type: PHAssetResourceType, probe: ResourceProbe)],
        cloudShared: Bool
    ) -> Availability {
        var result = availability(probes: files.map(\.probe), cloudShared: cloudShared)
        let renders = files.filter { $0.type == .fullSizePhoto || $0.type == .fullSizeVideo }
        if !renders.isEmpty {
            result.locallyAvailable = availability(probes: renders.map(\.probe), cloudShared: cloudShared).locallyAvailable
        }
        return result
    }

    private static let recipeTypes: Set<PHAssetResourceType> = [
        .adjustmentData, .adjustmentBasePhoto, .adjustmentBaseVideo, .adjustmentBasePairedVideo,
    ]

    static func probe(_ resource: PHAssetResource) -> ResourceProbe {
        ResourceProbe(
            locallyAvailable: resourceLocallyAvailable(resource),
            inCloud: resourceInCloud(resource)
        )
    }

    private static func preferredResource(_ resources: [PHAssetResource]) -> PHAssetResource? {
        let preferred: [PHAssetResourceType] = [
            .photo, .fullSizePhoto, .video, .fullSizeVideo, .audio, .pairedVideo, .photoProxy,
        ]
        for type in preferred {
            if let match = resources.first(where: { $0.type == type }) { return match }
        }
        return resources.first
    }

    /// Public PhotoKit has no `PHAssetResource.isLocallyAvailable`. Prefer a
    /// real getter on the resource via the exception-safe shim; never KVC
    /// `PHAsset` for this key.
    private static func resourceLocallyAvailable(_ resource: PHAssetResource) -> Bool? {
        if let value = SafeKVC.bool(resource, PhotoKitPrivateKey.isLocallyAvailable) {
            return value
        }
        return SafeKVC.bool(resource, PhotoKitPrivateKey.locallyAvailable)
    }

    private static func resourceInCloud(_ resource: PHAssetResource) -> Bool? {
        SafeKVC.bool(resource, PhotoKitPrivateKey.isInCloud)
    }

    static func resourceByteSize(_ resource: PHAssetResource) -> Int? {
        if #available(macOS 27, *) {
            if let size = resource.dataSize, size > 0 {
                return size
            }
        }
        if let size = SafeKVC.int(resource, PhotoKitPrivateKey.fileSize), size > 0 {
            return size
        }
        return nil
    }
}
