import Foundation

/// What is selected in the Photos app, resolved against the library
/// PhotoKit reads.
public struct SelectionPayload: Sendable, Equatable, Codable {
    public var items: [AssetRow]
    public var count: Int
    /// How many items Photos reports as selected.
    public var selected: Int
    /// Photos identifiers PhotoKit's library does not hold. Photos can have
    /// a library open other than the System Photo Library PhotoCTL reads,
    /// and PhotoCTL does not guess which library these belong to.
    public var notInLibrary: [String]
    /// True when more items were selected than one answer carries.
    public var truncated: Bool

    public static let maxItems = 500

    public init(items: [AssetRow], selected: Int, notInLibrary: [String], truncated: Bool = false) {
        self.items = items
        self.count = items.count
        self.selected = selected
        self.notInLibrary = notInLibrary
        self.truncated = truncated
    }

    /// The error when Photos has items selected and PhotoKit reads none of
    /// them. With limited Photos access they may be photos PhotoCTL was not
    /// given, so the message does not blame another library alone.
    public static func noneReadable(selected: Int, limited: Bool) -> PhotoCTLError {
        if limited {
            return .libraryMismatch(
                "Photos has \(selected) item(s) selected, and PhotoCTL can read none of them. "
                    + "Its Photos access is limited, so they may be outside the photos it was given. "
                    + "Photos may also have a library open other than the System Photo Library."
            )
        }
        return .libraryMismatch(
            "Photos has \(selected) item(s) selected, and none is in the library PhotoCTL reads. "
                + "Photos may have a library open other than the System Photo Library."
        )
    }
}
