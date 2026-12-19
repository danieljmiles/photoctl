import Photos
import PhotoCTLCore

enum PhotoKitNames {
    static func mediaType(_ type: PHAssetMediaType) -> String {
        switch type {
        case .image: return "photo"
        case .video: return "video"
        case .audio: return "audio"
        default: return "unknown"
        }
    }

    static func mediaSubtypes(_ subtypes: PHAssetMediaSubtype, resources: [PHAssetResource] = []) -> [String] {
        var names: [String] = []
        if subtypes.contains(.photoPanorama) { names.append("panorama") }
        if subtypes.contains(.photoHDR) { names.append("hdr") }
        if subtypes.contains(.photoScreenshot) { names.append("screenshot") }
        if subtypes.contains(.photoLive) { names.append("live") }
        if subtypes.contains(.photoDepthEffect) { names.append("depth") }
        if subtypes.contains(.videoStreamed) { names.append("streamed") }
        if subtypes.contains(.videoHighFrameRate) { names.append("slo-mo") }
        if subtypes.contains(.videoTimelapse) { names.append("timelapse") }
        if subtypes.contains(.videoCinematic) { names.append("cinematic") }
        if subtypes.contains(.spatialMedia) { names.append("spatial") }
        if subtypes.contains(.photoAnimation) { names.append("animated") }
        if subtypes.contains(.videoScreenRecording) { names.append("screenRecording") }
        if resources.contains(where: isRAWResource), !names.contains(where: { $0.lowercased() == "raw" }) {
            names.append("raw")
        }
        return names
    }

    static func sourceType(_ source: PHAssetSourceType) -> String {
        if source.contains(.typeCloudShared) { return "cloudShared" }
        if source.contains(.typeiTunesSynced) { return "iTunesSynced" }
        if source.contains(.typeUserLibrary) { return "userLibrary" }
        return "unknown"
    }

    static func playbackStyle(_ style: PHAsset.PlaybackStyle) -> String {
        switch style {
        case .image: return "image"
        case .imageAnimated: return "imageAnimated"
        case .livePhoto: return "livePhoto"
        case .video: return "video"
        case .videoLooping: return "videoLooping"
        default: return "unsupported"
        }
    }

    static func albumType(of collection: PHAssetCollection) -> String {
        switch collection.assetCollectionType {
        case .smartAlbum:
            return "smart"
        case .album:
            if collection.assetCollectionSubtype == .albumCloudShared {
                return "shared"
            }
            return "user"
        default:
            return "other"
        }
    }

    static func albumSubtype(of collection: PHAssetCollection) -> String {
        switch collection.assetCollectionSubtype {
        case .albumRegular: return "regular"
        case .albumSyncedEvent: return "syncedEvent"
        case .albumSyncedFaces: return "syncedFaces"
        case .albumSyncedAlbum: return "syncedAlbum"
        case .albumImported: return "imported"
        case .albumMyPhotoStream: return "myPhotoStream"
        case .albumCloudShared: return "cloudShared"
        case .smartAlbumGeneric: return "generic"
        case .smartAlbumPanoramas: return "panoramas"
        case .smartAlbumVideos: return "videos"
        case .smartAlbumFavorites: return "favorites"
        case .smartAlbumTimelapses: return "timelapses"
        case .smartAlbumAllHidden: return "allHidden"
        case .smartAlbumRecentlyAdded: return "recentlyAdded"
        case .smartAlbumBursts: return "bursts"
        case .smartAlbumSlomoVideos: return "slomoVideos"
        case .smartAlbumUserLibrary: return "userLibrary"
        case .smartAlbumSelfPortraits: return "selfPortraits"
        case .smartAlbumScreenshots: return "screenshots"
        case .smartAlbumDepthEffect: return "depthEffect"
        case .smartAlbumLivePhotos: return "livePhotos"
        case .smartAlbumAnimated: return "animated"
        case .smartAlbumLongExposures: return "longExposures"
        case .smartAlbumUnableToUpload: return "unableToUpload"
        case .smartAlbumRAW: return "RAW"
        case .smartAlbumCinematic: return "cinematic"
        case .smartAlbumSpatial: return "spatial"
        case .smartAlbumScreenRecordings: return "screenRecordings"
        default:
            return "other"
        }
    }

    static func folderType(of list: PHCollectionList) -> String {
        switch list.collectionListType {
        case .smartFolder: return "smartFolder"
        case .folder: return "folder"
        default: return "momentList"
        }
    }

    static func resourceType(_ type: PHAssetResourceType) -> String {
        switch type {
        case .photo: return "photo"
        case .video: return "video"
        case .audio: return "audio"
        case .alternatePhoto: return "alternatePhoto"
        case .fullSizePhoto: return "fullSizePhoto"
        case .fullSizeVideo: return "fullSizeVideo"
        case .adjustmentData: return "adjustmentData"
        case .adjustmentBasePhoto: return "adjustmentBasePhoto"
        case .pairedVideo: return "pairedVideo"
        case .fullSizePairedVideo: return "fullSizePairedVideo"
        case .adjustmentBasePairedVideo: return "adjustmentBasePairedVideo"
        case .adjustmentBaseVideo: return "adjustmentBaseVideo"
        case .photoProxy: return "photoProxy"
        default: return "resource-\(type.rawValue)"
        }
    }

    static func isRAWResource(_ resource: PHAssetResource) -> Bool {
        let uti = resource.uniformTypeIdentifier.lowercased()
        let name = resource.originalFilename.lowercased()
        if uti.contains("raw") || uti.contains("adobe.raw") { return true }
        return name.hasSuffix(".dng") || name.hasSuffix(".raf") || name.hasSuffix(".cr2")
            || name.hasSuffix(".cr3") || name.hasSuffix(".nef") || name.hasSuffix(".arw")
            || name.hasSuffix(".orf") || name.hasSuffix(".rw2")
    }
}
