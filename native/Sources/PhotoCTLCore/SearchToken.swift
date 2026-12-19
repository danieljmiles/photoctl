import Foundation

/// What the text of a `search` names.
///
/// A query that names one asset is resolved by exact lookup, the way `show`
/// does, before any scan runs. It is never compared as a substring: the
/// identifiers are UUIDs, so `search 769` matched a handful of unrelated
/// assets, and reading the cloud identifier in order to compare it cost one
/// PhotoKit round trip for every asset the scan touched.
public enum SearchToken: Equatable, Sendable {
    /// The stable id PhotoCTL prints, for example `769`.
    case numericID(Int)
    /// A Photos local identifier, for example `UUID/L0/001`.
    case localIdentifier(String)
    /// Free text, matched against filenames and album titles.
    ///
    /// A cloud identifier has no shape that tells it apart from a word, so it
    /// arrives here too. A caller that can resolve one resolves it once,
    /// before the scan, never per asset.
    case text(String)

    public static func classify(_ raw: String) -> SearchToken {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = Int(trimmed) { return .numericID(id) }
        if PhotoKitIdentifiers.looksLikeLocalIdentifier(trimmed) { return .localIdentifier(trimmed) }
        return .text(trimmed)
    }

    /// True when the query names one asset instead of describing many.
    public var namesOneAsset: Bool {
        switch self {
        case .numericID, .localIdentifier: return true
        case .text: return false
        }
    }

    /// The token in the form `show` accepts.
    public var lookupToken: String {
        switch self {
        case .numericID(let id): return String(id)
        case .localIdentifier(let token), .text(let token): return token
        }
    }
}
