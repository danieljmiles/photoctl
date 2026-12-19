import Foundation

/// Shared folding for album titles and filename search.
///
/// macOS screen recordings put U+202F (narrow no-break space) before
/// AM/PM. A query typed with a regular space must still match.
public enum SearchText {
    public static func normalize(_ text: String) -> String {
        let folded = text.trimmingCharacters(in: .whitespacesAndNewlines).folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        return folded.split { $0.isWhitespace }.joined(separator: " ")
    }

    public static func contains(_ haystack: String, query: String) -> Bool {
        let needle = normalize(query)
        return !needle.isEmpty && normalize(haystack).contains(needle)
    }
}
