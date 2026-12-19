import Foundation

/// How much of the library a browse actually read.
///
/// `recent`, `search` and `favorites` push what PhotoKit can express into
/// the fetch predicate: the date range, the media type, favorite, hidden.
/// Those narrow the fetch itself. Everything else has to be tested one asset
/// at a time after the fetch -- `--subtype`, `--in-cloud`, `--local`,
/// `--near`, and search text -- so that walk stops after
/// `AssetQuery.maxScan` assets. One read cannot pull a whole library
/// through the host.
///
/// A walk that stops at the cap describes the newest slice of the library,
/// not the library. Without this report a caller cannot tell that answer
/// from a complete one, or an empty one from a real miss, so every browse
/// carries the report and the host prints it on stderr.
public struct ScanReport: Sendable, Equatable, Codable {
    /// The code the stderr notice carries, for agents routing on it.
    public static let code = "scan_truncated"
    /// The code when the scan was whole but Vision could not read some images.
    public static let unreadableCode = "images_unreadable"

    /// True when the walk stopped at `scanLimit` with assets still unread.
    public var truncated: Bool
    /// Assets the walk read.
    public var scanned: Int
    /// The cap the walk stops at.
    public var scanLimit: Int
    /// How many assets the walk had to choose from: everything the fetch
    /// predicate selected, which is the population `scanned` is a slice of.
    /// Not a match count -- `returned` is the match count. Filled only when
    /// the walk stopped early, so the extra count is paid once on a cut
    /// answer and never on a complete one.
    public var candidates: Int?
    /// Rows the command returned.
    public var returned: Int
    /// Images a Vision filter could not read: unknown, not misses. Nil
    /// when the query has no Vision filter.
    public var unreadable: Int?
    /// What to do about them, in the words a cursor page's `coverage.note`
    /// uses. Nil when every image was read.
    public var unreadableNote: String?

    public init(
        truncated: Bool = false,
        scanned: Int = 0,
        scanLimit: Int = AssetQuery.maxScan,
        candidates: Int? = nil,
        returned: Int = 0,
        unreadable: Int? = nil,
        unreadableNote: String? = nil
    ) {
        self.truncated = truncated
        self.scanned = scanned
        self.scanLimit = scanLimit
        self.candidates = candidates
        self.returned = returned
        self.unreadable = unreadable
        self.unreadableNote = unreadableNote
    }

    /// One line for a person, on stderr. Empty when nothing was cut and
    /// every image was read.
    public var humanNotice: String {
        var parts: [String] = []
        if truncated {
            let population = candidates.map { " of \(ScanReport.grouped($0))" } ?? ""
            parts.append(
                "incomplete. Read the newest \(ScanReport.grouped(scanned))\(population) assets "
                    + "and stopped there; \(ScanReport.grouped(returned)) rows returned. "
                    + "Use --cursor start to page through the rest."
            )
        }
        if let unreadableNote { parts.append(unreadableNote) }
        return parts.isEmpty ? "" : "photoctl: " + parts.joined(separator: " ")
    }

    /// One object for a machine, on stderr, in the shape errors already use.
    /// Empty when nothing was cut and every image was read.
    public func jsonDictionary() -> [String: Any] {
        guard truncated || unreadableNote != nil else { return [:] }
        var object: [String: Any] = [
            "status": "partial",
            "code": truncated ? ScanReport.code : ScanReport.unreadableCode,
            "message": humanNotice,
            "truncated": truncated,
            "scanned": scanned,
            "scanLimit": scanLimit,
            "returned": returned,
        ]
        if let candidates { object["candidates"] = candidates }
        if let unreadable, unreadable > 0 { object["unreadable"] = unreadable }
        return object
    }

    /// Group digits in threes without letting a locale pick the separator.
    /// The notice is a fixed contract, so `46,030` must not become `46.030`
    /// on an Italian Mac.
    static func grouped(_ value: Int) -> String {
        guard value >= 0 else { return String(value) }
        var digits = Array(String(value))
        var tail: [Character] = []
        while digits.count > 3 {
            tail = [","] + digits.suffix(3) + tail
            digits.removeLast(3)
        }
        return String(digits + tail)
    }
}

/// Asset rows plus how much of the library they came from.
public struct AssetListResult: Sendable, Equatable {
    public var rows: [AssetRow]
    public var scan: ScanReport

    public init(rows: [AssetRow], scan: ScanReport) {
        self.rows = rows
        self.scan = scan
    }
}
