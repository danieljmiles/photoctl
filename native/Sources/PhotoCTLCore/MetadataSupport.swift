import Foundation

/// Which asset fields this Mac's PhotoKit can read, found by the host at
/// run time. `capabilities` reports it, so an agent can tell "unknown here"
/// from "none".
public struct MetadataSupport: Sendable, Equatable, Codable {
    /// `PHAsset.addedDate`, macOS 26.
    public var addedDate = false
    /// PhotoKit can sort a fetch by the date added.
    public var addedDateSort = false
    /// PhotoKit can filter a fetch by the date added.
    public var addedDateFilter = false
    /// Caption and keywords, macOS 27.
    public var extendedMetadata = false
    /// Star rating, macOS 27.
    public var rating = false
    /// Text and labels Vision computes from the image on this Mac.
    public var vision = true

    public init() {}

    /// The fields a detail record leaves unknown on this Mac.
    public var unsupportedDetailFields: [String] {
        var fields: [String] = []
        if !addedDate { fields.append("addedDate") }
        if !extendedMetadata { fields += ["caption", "keywords"] }
        if !rating { fields.append("rating") }
        return fields
    }
}
