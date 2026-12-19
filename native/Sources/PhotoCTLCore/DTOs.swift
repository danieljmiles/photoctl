import Foundation

public struct LocationDTO: Sendable, Equatable, Codable {
    public var lat: Double
    public var lon: Double
    public init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }
}

public struct AlbumCandidate: Sendable, Equatable, Codable {
    public var id: Int
    public var localIdentifier: String
    public var title: String
    public var type: String
    public init(id: Int, localIdentifier: String, title: String, type: String) {
        self.id = id
        self.localIdentifier = localIdentifier
        self.title = title
        self.type = type
    }
    public var jsonObject: [String: Any] {
        ["id": id, "localIdentifier": localIdentifier, "title": title, "type": type]
    }
}

public struct AlbumRow: Sendable, Equatable, Codable {
    public var id: Int
    public var localIdentifier: String
    public var cloudIdentifier: String?
    public var title: String
    public var type: String
    public var subtype: String
    public var assetCount: Int
    public var startDate: String?
    public var endDate: String?
    public init(id: Int, localIdentifier: String, cloudIdentifier: String? = nil, title: String, type: String, subtype: String, assetCount: Int, startDate: String? = nil, endDate: String? = nil) {
        self.id = id
        self.localIdentifier = localIdentifier
        self.cloudIdentifier = cloudIdentifier
        self.title = title
        self.type = type
        self.subtype = subtype
        self.assetCount = assetCount
        self.startDate = startDate
        self.endDate = endDate
    }
    public var candidate: AlbumCandidate {
        AlbumCandidate(id: id, localIdentifier: localIdentifier, title: title, type: type)
    }
}

public struct FolderRow: Sendable, Equatable, Codable {
    public var id: Int
    public var localIdentifier: String
    public var title: String
    public var type: String
    public var childCount: Int
    public init(id: Int, localIdentifier: String, title: String, type: String, childCount: Int) {
        self.id = id
        self.localIdentifier = localIdentifier
        self.title = title
        self.type = type
        self.childCount = childCount
    }
}

public struct AssetRow: Sendable, Equatable, Codable {
    public var id: Int
    public var localIdentifier: String
    public var cloudIdentifier: String?
    public var mediaType: String
    public var mediaSubtypes: [String]
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var duration: Double?
    public var creationDate: String?
    public var modificationDate: String?
    public var favorite: Bool
    public var hidden: Bool
    public var representsBurst: Bool
    public var burstIdentifier: String?
    public var inCloud: Bool
    public var locallyAvailable: Bool
    public var hasAdjustments: Bool
    public var sourceType: String
    public var originalFilename: String?
    public var uti: String?
    /// When the asset joined the library. Absent before macOS 26, where
    /// PhotoKit does not publish it: absent means unknown, not "never".
    public var addedDate: String?
    public init(id: Int, localIdentifier: String, cloudIdentifier: String? = nil, mediaType: String, mediaSubtypes: [String] = [], pixelWidth: Int, pixelHeight: Int, duration: Double? = nil, creationDate: String? = nil, modificationDate: String? = nil, favorite: Bool, hidden: Bool = false, representsBurst: Bool = false, burstIdentifier: String? = nil, inCloud: Bool = false, locallyAvailable: Bool = true, hasAdjustments: Bool = false, sourceType: String = "userLibrary", originalFilename: String? = nil, uti: String? = nil, addedDate: String? = nil) {
        self.id = id
        self.localIdentifier = localIdentifier
        self.cloudIdentifier = cloudIdentifier
        self.mediaType = mediaType
        self.mediaSubtypes = mediaSubtypes
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.duration = duration
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.favorite = favorite
        self.hidden = hidden
        self.representsBurst = representsBurst
        self.burstIdentifier = burstIdentifier
        self.inCloud = inCloud
        self.locallyAvailable = locallyAvailable
        self.hasAdjustments = hasAdjustments
        self.sourceType = sourceType
        self.originalFilename = originalFilename
        self.uti = uti
        self.addedDate = addedDate
    }
}

public struct ResourceRow: Sendable, Equatable, Codable {
    public var type: String
    public var originalFilename: String
    public var uti: String
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var fileSize: Int?
    /// Stored in iCloud. The file can be on this Mac as well.
    public var inCloud: Bool
    /// The file is on this Mac. Nil when PhotoKit does not say.
    public var locallyAvailable: Bool?
    public init(type: String, originalFilename: String, uti: String, pixelWidth: Int? = nil, pixelHeight: Int? = nil, fileSize: Int? = nil, inCloud: Bool = false, locallyAvailable: Bool? = nil) {
        self.type = type
        self.originalFilename = originalFilename
        self.uti = uti
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.fileSize = fileSize
        self.inCloud = inCloud
        self.locallyAvailable = locallyAvailable
    }
}

public struct AssetDetail: Sendable, Equatable, Codable {
    public var id: Int
    public var localIdentifier: String
    public var cloudIdentifier: String?
    public var mediaType: String
    public var mediaSubtypes: [String]
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var duration: Double?
    public var creationDate: String?
    public var modificationDate: String?
    public var favorite: Bool
    public var hidden: Bool
    public var representsBurst: Bool
    public var burstIdentifier: String?
    public var inCloud: Bool
    public var locallyAvailable: Bool
    public var hasAdjustments: Bool
    public var sourceType: String
    public var originalFilename: String?
    public var uti: String?
    public var addedDate: String?
    public var playbackStyle: String
    public var location: LocationDTO?
    public var albums: [AlbumRow]
    public var resources: [ResourceRow]
    /// The caption written in Photos (macOS 27). Nil when there is none, or
    /// when `unsupported` names it.
    public var caption: String?
    /// Keywords (macOS 27). Empty when there are none; nil when
    /// `unsupported` names it.
    public var keywords: [String]?
    /// Star rating, 0 when unset (macOS 27).
    public var rating: Int?
    /// Fields this Mac's PhotoKit cannot read, so a missing value is unknown
    /// rather than empty.
    public var unsupported: [String]
    public init(row: AssetRow, playbackStyle: String, location: LocationDTO?, albums: [AlbumRow], resources: [ResourceRow], caption: String? = nil, keywords: [String]? = nil, rating: Int? = nil, unsupported: [String] = []) {
        id = row.id
        localIdentifier = row.localIdentifier
        cloudIdentifier = row.cloudIdentifier
        mediaType = row.mediaType
        mediaSubtypes = row.mediaSubtypes
        pixelWidth = row.pixelWidth
        pixelHeight = row.pixelHeight
        duration = row.duration
        creationDate = row.creationDate
        modificationDate = row.modificationDate
        favorite = row.favorite
        hidden = row.hidden
        representsBurst = row.representsBurst
        burstIdentifier = row.burstIdentifier
        inCloud = row.inCloud
        locallyAvailable = row.locallyAvailable
        hasAdjustments = row.hasAdjustments
        sourceType = row.sourceType
        originalFilename = row.originalFilename
        uti = row.uti
        addedDate = row.addedDate
        self.playbackStyle = playbackStyle
        self.location = location
        self.albums = albums
        self.resources = resources
        self.caption = caption
        self.keywords = keywords
        self.rating = rating
        self.unsupported = unsupported
    }

    /// The row this record extends.
    public var row: AssetRow {
        AssetRow(
            id: id, localIdentifier: localIdentifier, cloudIdentifier: cloudIdentifier,
            mediaType: mediaType, mediaSubtypes: mediaSubtypes,
            pixelWidth: pixelWidth, pixelHeight: pixelHeight, duration: duration,
            creationDate: creationDate, modificationDate: modificationDate,
            favorite: favorite, hidden: hidden, representsBurst: representsBurst,
            burstIdentifier: burstIdentifier, inCloud: inCloud, locallyAvailable: locallyAvailable,
            hasAdjustments: hasAdjustments, sourceType: sourceType,
            originalFilename: originalFilename, uti: uti, addedDate: addedDate
        )
    }
}

public struct AlbumListPayload: Sendable, Equatable, Codable {
    public var albums: [AlbumRow]
    public var count: Int
    public init(albums: [AlbumRow]) {
        self.albums = albums
        self.count = albums.count
    }
}

public struct FolderListPayload: Sendable, Equatable, Codable {
    public var folders: [FolderRow]
    public var albums: [AlbumRow]
    public var folder: FolderRow?
    public var count: Int
    public init(folders: [FolderRow], albums: [AlbumRow] = [], folder: FolderRow? = nil) {
        self.folders = folders
        self.albums = albums
        self.folder = folder
        self.count = folders.count + albums.count
    }
}

public struct AssetShowPayload: Sendable, Equatable, Codable {
    public var asset: AssetRow
    public var albums: [AlbumRow]
    public init(asset: AssetRow, albums: [AlbumRow]) {
        self.asset = asset
        self.albums = albums
    }
}

public struct ResourcesPayload: Sendable, Equatable, Codable {
    public var id: Int
    public var localIdentifier: String
    public var resources: [ResourceRow]
    public var count: Int
    public init(id: Int, localIdentifier: String, resources: [ResourceRow]) {
        self.id = id
        self.localIdentifier = localIdentifier
        self.resources = resources
        self.count = resources.count
    }
}

public struct StatsPayload: Sendable, Equatable, Codable {
    public var photos: Int
    public var videos: Int
    public var audio: Int
    public var favorites: Int
    public var hidden: Int
    public var screenshots: Int
    public var selfies: Int
    public var panoramas: Int
    public var livePhotos: Int
    public var bursts: Int
    public var userAlbums: Int
    public var smartAlbums: Int
    public var sharedAlbums: Int
    public var limitedLibrary: Bool
    public var authorization: String
    public init(photos: Int, videos: Int, audio: Int, favorites: Int, hidden: Int, screenshots: Int, selfies: Int, panoramas: Int, livePhotos: Int, bursts: Int, userAlbums: Int, smartAlbums: Int, sharedAlbums: Int = 0, limitedLibrary: Bool, authorization: String) {
        self.photos = photos
        self.videos = videos
        self.audio = audio
        self.favorites = favorites
        self.hidden = hidden
        self.screenshots = screenshots
        self.selfies = selfies
        self.panoramas = panoramas
        self.livePhotos = livePhotos
        self.bursts = bursts
        self.userAlbums = userAlbums
        self.smartAlbums = smartAlbums
        self.sharedAlbums = sharedAlbums
        self.limitedLibrary = limitedLibrary
        self.authorization = authorization
    }
}

public struct AssetSnapshot: Sendable, Equatable {
    public var row: AssetRow
    public var location: LocationDTO?
    public var playbackStyle: String
    public var albumTitles: [String]
    public var albumLocalIdentifiers: [String]
    public var resourceFilenames: [String]
    public var resources: [ResourceRow]
    public var creationDate: Date?
    public var modificationDate: Date?
    public var addedDate: Date?
    /// Read only when a filter needs them (macOS 27); nil means not read.
    public var caption: String?
    public var keywords: [String]?
    public init(row: AssetRow, location: LocationDTO? = nil, playbackStyle: String = "image", albumTitles: [String] = [], albumLocalIdentifiers: [String] = [], resourceFilenames: [String] = [], resources: [ResourceRow] = [], creationDate: Date? = nil, modificationDate: Date? = nil, addedDate: Date? = nil, caption: String? = nil, keywords: [String]? = nil) {
        self.row = row
        self.location = location
        self.playbackStyle = playbackStyle
        self.albumTitles = albumTitles
        self.albumLocalIdentifiers = albumLocalIdentifiers
        self.resourceFilenames = resourceFilenames
        self.resources = resources
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.addedDate = addedDate
        self.caption = caption
        self.keywords = keywords
    }
}
