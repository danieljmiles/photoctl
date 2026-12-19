import Foundation

public enum AlbumNames {
    public static func normalize(_ title: String) -> String {
        SearchText.normalize(title)
    }

    public static func searchMatch(title: String, query: String) -> Bool {
        if title.localizedStandardContains(query) { return true }
        let needle = normalize(query)
        return !needle.isEmpty && normalize(title).contains(needle)
    }

    /// `noun` names what was looked for, in a miss and in an ambiguous
    /// title: folders are resolved here too, and were reported as albums.
    public static func resolve<T>(
        query: String,
        items: [T],
        title: (T) -> String,
        candidate: (T) -> AlbumCandidate,
        noun: String = "Album"
    ) throws -> T {
        let exact = items.filter { title($0) == query }
        if let chosen = try pick(exact, query: query, candidate: candidate, noun: noun) { return chosen }
        let caseInsensitive = items.filter { title($0).caseInsensitiveCompare(query) == .orderedSame }
        if let chosen = try pick(caseInsensitive, query: query, candidate: candidate, noun: noun) { return chosen }
        let needle = normalize(query)
        let normalized = items.filter { normalize(title($0)) == needle }
        if let chosen = try pick(normalized, query: query, candidate: candidate, noun: noun) { return chosen }
        throw PhotoCTLError.notFound("\(noun) named \(query) was not found.")
    }

    private static func pick<T>(_ matches: [T], query: String, candidate: (T) -> AlbumCandidate, noun: String) throws -> T? {
        if matches.count == 1 { return matches[0] }
        if matches.count > 1 {
            throw PhotoCTLError.ambiguousAlbum(query: query, candidates: matches.map(candidate), noun: noun)
        }
        return nil
    }
}
