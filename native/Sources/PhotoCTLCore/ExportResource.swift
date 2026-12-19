import Foundation

/// Which of an asset's files an export writes.
public enum ExportRole: String, Sendable, Codable, CaseIterable {
    /// The file as it was imported: the photo, video, or audio.
    case original
    /// Photos' full-size render of the current edit.
    case edited
    /// The video half of a Live Photo, as captured.
    case live
    /// The second original of a RAW+JPEG pair.
    case raw

    public static func parse(_ raw: String) throws -> ExportRole {
        guard let role = ExportRole(rawValue: raw.lowercased()) else {
            throw PhotoCTLError.invalidArgument("resource", "expected original, edited, live, or raw")
        }
        return role
    }
}

/// One file the host wrote into the descriptor the client gave it.
public struct ExportedResource: Sendable, Equatable, Codable {
    public var id: Int
    public var localIdentifier: String
    public var role: String
    /// The PhotoKit resource type it came from, for example `pairedVideo`.
    public var type: String
    /// The resource's own filename; an edit's is often `FullSizeRender`.
    public var resourceFilename: String
    /// The asset's original filename, which names the exported file.
    public var assetFilename: String?
    public var uti: String
    public var bytes: Int
    public var sha256: String

    public init(id: Int, localIdentifier: String, role: String, type: String, resourceFilename: String, assetFilename: String?, uti: String, bytes: Int, sha256: String) {
        self.id = id
        self.localIdentifier = localIdentifier
        self.role = role
        self.type = type
        self.resourceFilename = resourceFilename
        self.assetFilename = assetFilename
        self.uti = uti
        self.bytes = bytes
        self.sha256 = sha256
    }
}
