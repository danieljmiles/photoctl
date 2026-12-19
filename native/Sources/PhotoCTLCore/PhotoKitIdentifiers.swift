import Foundation

/// Photos identifier shapes. Local ids look like `UUID/L0/001`.
/// Cloud tokens are archival strings and must not be fed to
/// `localIdentifierMappings(for:)` when they already look local —
/// that PhotoKit call raises an Objective-C exception (SIGABRT).
public enum PhotoKitIdentifiers {
    public static func looksLikeLocalIdentifier(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return false }
        let uuid = parts[0]
        let lane = parts[1]
        let index = parts[2]
        guard uuid.count == 36, uuid.filter({ $0 == "-" }).count == 4 else { return false }
        let hex = uuid.replacingOccurrences(of: "-", with: "")
        guard hex.count == 32, hex.allSatisfy(\.isHexDigit) else { return false }
        guard lane.first == "L", lane.dropFirst().allSatisfy(\.isNumber), lane.count > 1 else { return false }
        return !index.isEmpty && index.allSatisfy(\.isNumber)
    }

    /// A cloud mapping candidate is a non-empty token that is not a numeric
    /// PhotoCTL id and not a Photos local identifier.
    public static func looksLikeCloudToken(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return false }
        if looksLikeLocalIdentifier(trimmed) { return false }
        if Int(trimmed) != nil { return false }
        return true
    }

    /// PhotoKit `fetch…(withLocalIdentifiers:)` can return an asset when only
    /// the UUID *or* the `/L0/001` tail matches. Callers must require equality
    /// with the requested token or they silently show the wrong photo.
    public static func acceptedLocalIdentifier(requested: String, fetched: String?) -> String? {
        guard looksLikeLocalIdentifier(requested), let fetched, fetched == requested else {
            return nil
        }
        return fetched
    }
}
