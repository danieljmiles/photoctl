import Foundation

/// `duplicates`: groups of assets that are the same file imported more
/// than once.
///
/// Photos keeps its own duplicate fingerprints in its database, and public
/// PhotoKit does not publish them. So PhotoCTL finds exact copies from what
/// PhotoKit does publish, in three narrowing steps:
///
/// 1. Same capture instant (to the millisecond), media type, pixel size and
///    duration. One pass over asset metadata; no file is read.
/// 2. Same original file size and format, read from each candidate's
///    original resource.
/// 3. With `--verify`, the same SHA-256 of the original's bytes. Only this
///    step makes a group `exact`; before it a group is `unverified`.
///
/// What is not a duplicate here: a resized or re-encoded copy has other
/// dimensions or another size, so it never groups. Burst siblings never
/// meet, because PhotoKit returns one photo per burst. An edited copy keeps
/// its original, so it groups with the others and is marked `edited`.
public struct DuplicateQuery: Sendable, Equatable {
    public var mediaType: MediaTypeFilter
    public var createdAfter: Date?
    public var createdBefore: Date?
    public var album: AlbumSelector?
    public var verify: Bool
    public var allowNetwork: Bool
    public var limit: Int
    public var offset: Int

    public static let defaultLimit = 25
    public static let maxLimit = 200

    public init(
        mediaType: MediaTypeFilter = .all,
        createdAfter: Date? = nil,
        createdBefore: Date? = nil,
        album: AlbumSelector? = nil,
        verify: Bool = false,
        allowNetwork: Bool = false,
        limit: Int = DuplicateQuery.defaultLimit,
        offset: Int = 0
    ) {
        self.mediaType = mediaType
        self.createdAfter = createdAfter
        self.createdBefore = createdBefore
        self.album = album
        self.verify = verify
        self.allowNetwork = allowNetwork
        self.limit = limit
        self.offset = offset
    }
}

/// One asset as the grouping sees it.
public struct DuplicateCandidate: Sendable, Equatable {
    public var key: String
    public var captured: Date
    public var mediaType: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var duration: Double?
    /// The original resource's size and format, read in step 2.
    public var bytes: Int?
    public var uti: String?
    /// SHA-256 of the original's bytes, read in step 3.
    public var sha256: String?
    /// Why the bytes could not be read, when they could not.
    public var unreadable: String?

    public init(key: String, captured: Date, mediaType: String, pixelWidth: Int, pixelHeight: Int, duration: Double? = nil, bytes: Int? = nil, uti: String? = nil, sha256: String? = nil, unreadable: String? = nil) {
        self.key = key
        self.captured = captured
        self.mediaType = mediaType
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.duration = duration
        self.bytes = bytes
        self.uti = uti
        self.sha256 = sha256
        self.unreadable = unreadable
    }

    /// Step 1's key. Milliseconds, because a file imported twice carries one
    /// capture time, while two shots a moment apart do not.
    public var signature: String {
        guard let millis = Int64(exactly: (captured.timeIntervalSinceReferenceDate * 1000).rounded()),
              duration == nil || Int64(exactly: (duration! * 100).rounded()) != nil else {
            return "invalid-metadata|\(key)"
        }
        let length = duration.map { String(Int64(($0 * 100).rounded())) } ?? "-"
        return "\(mediaType)|\(pixelWidth)x\(pixelHeight)|\(millis)|\(length)"
    }
}

public enum DuplicateGrouping {
    /// Step 1: candidates sharing a signature, newest first, in a fixed
    /// order so `--offset` pages through the same list every time.
    public static func candidateGroups(_ items: [DuplicateCandidate]) -> [[DuplicateCandidate]] {
        Dictionary(grouping: items, by: \.signature)
            .values
            .filter { $0.count >= 2 }
            .map { $0.sorted { $0.key < $1.key } }
            .sorted { lhs, rhs in
                if lhs[0].captured != rhs[0].captured { return lhs[0].captured > rhs[0].captured }
                return lhs[0].key < rhs[0].key
            }
    }

    /// Step 2: split a group by original size and format. A member whose
    /// size could not be read cannot be told apart from the others, so it
    /// stays with the members no other size matched, and `--verify` can
    /// still hash them. Members that share a size form their own group.
    public static func splitBySize(_ group: [DuplicateCandidate]) -> [[DuplicateCandidate]] {
        let unknown = group.filter { $0.bytes == nil }
        let bySize = Dictionary(grouping: group.filter { $0.bytes != nil }) { "\($0.bytes!)|\($0.uti ?? "")" }.values
        var parts = bySize
            .filter { $0.count >= 2 }
            .map { $0.sorted { $0.key < $1.key } }
            .sorted { $0[0].key < $1[0].key }
        if !unknown.isEmpty {
            let rest = (bySize.filter { $0.count == 1 }.flatMap { $0 } + unknown).sorted { $0.key < $1.key }
            if rest.count >= 2 { parts.append(rest) }
        }
        return parts
    }

    /// Step 3: a group is exact only when every member's bytes were read and
    /// they hash the same. A member that could not be read leaves the whole
    /// group unverified rather than guessed.
    public static func verify(_ group: [DuplicateCandidate]) -> (exact: [[DuplicateCandidate]], unverified: [DuplicateCandidate]?) {
        if group.contains(where: { $0.sha256 == nil }) {
            return ([], group)
        }
        let exact = Dictionary(grouping: group) { $0.sha256! }
            .values
            .filter { $0.count >= 2 }
            .map { $0.sorted { $0.key < $1.key } }
            .sorted { $0[0].key < $1[0].key }
        return (exact, nil)
    }
}

public struct DuplicateMember: Sendable, Equatable, Codable {
    public var id: Int
    public var localIdentifier: String
    public var originalFilename: String?
    public var creationDate: String?
    public var addedDate: String?
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var bytes: Int?
    public var uti: String?
    public var sha256: String?
    /// True when Photos holds an edit: the original is the shared file, the
    /// edited version differs.
    public var edited: Bool
    public var favorite: Bool
    public var unreadable: String?

    public init(row: AssetRow, candidate: DuplicateCandidate) {
        id = row.id
        localIdentifier = row.localIdentifier
        originalFilename = row.originalFilename
        creationDate = row.creationDate
        addedDate = row.addedDate
        pixelWidth = row.pixelWidth
        pixelHeight = row.pixelHeight
        bytes = candidate.bytes
        uti = candidate.uti
        sha256 = candidate.sha256
        edited = row.hasAdjustments
        favorite = row.favorite
        unreadable = candidate.unreadable
    }
}

public struct DuplicateGroup: Sendable, Equatable, Codable {
    /// `exact`: byte-identical originals. `unverified`: same capture time,
    /// type, dimensions, and original size and format; bytes not compared.
    public var kind: String
    public var members: [DuplicateMember]

    public init(kind: String, members: [DuplicateMember]) {
        self.kind = kind
        self.members = members
    }
}

public struct DuplicatesPayload: Sendable, Equatable, Codable {
    public var groups: [DuplicateGroup]
    public var count: Int
    /// Groups found in the part of the library read, before `--offset` and
    /// `--limit`. Verification can split or drop groups on this page.
    public var totalGroups: Int
    public var scanned: Int
    /// False when the scan stopped before the end of the library.
    public var complete: Bool
    public var verified: Bool
    public var nextOffset: Int?
    public var notes: [String]

    public init(groups: [DuplicateGroup], totalGroups: Int, scanned: Int, complete: Bool, verified: Bool, nextOffset: Int?, notes: [String]) {
        self.groups = groups
        self.count = groups.count
        self.totalGroups = totalGroups
        self.scanned = scanned
        self.complete = complete
        self.verified = verified
        self.nextOffset = nextOffset
        self.notes = notes
    }
}
