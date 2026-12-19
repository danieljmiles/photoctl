import Foundation

/// An asset a phase offers, and whether the phase already matched it to the
/// search text. The asset a query names and the assets of a matching album
/// match by what they are; only the filename scan tests the text.
public struct BrowseCandidate<Asset> {
    public let asset: Asset
    public let textMatched: Bool

    public init(asset: Asset, textMatched: Bool) {
        self.asset = asset
        self.textMatched = textMatched
    }
}

/// `recent`, `search`, and `favorites`, for any library that can offer its
/// assets as walk sources. `LivePhotoLibrary` and the test fake both read
/// through here, so a test exercises the walk production runs.
public enum Browse {
    public typealias Candidate<Asset> = BrowseCandidate<Asset>

    /// The phases `query` reads, in order: for a text search the named
    /// asset, then matching albums, then the filename scan; otherwise the
    /// library (or the album `--album` scopes it to) alone. A text search
    /// always has three phases, empty or not, so a cursor's phase number
    /// means the same thing on every page.
    public static func phases<Asset>(
        query: SearchQuery,
        named: WalkItem<Candidate<Asset>>?,
        albums: [WalkSource<Candidate<Asset>>],
        library: WalkSource<Candidate<Asset>>,
        albumMembers: @escaping () -> Set<String>
    ) -> [WalkPhase<Candidate<Asset>>] {
        guard query.usesTextScan else {
            return [WalkPhase(sources: [library])]
        }
        let namedKey = named.map { Set([$0.key]) } ?? []
        return [
            WalkPhase(sources: named.map { [WalkSource.array([$0])] } ?? []),
            WalkPhase(sources: query.album == nil ? albums : [], excluded: { namedKey }),
            WalkPhase(sources: [library], excluded: {
                query.album == nil ? namedKey.union(albumMembers()) : namedKey
            }),
        ]
    }

    /// Refuse a question this Mac's PhotoKit cannot answer, instead of
    /// answering a different one.
    public static func check(_ query: SearchQuery, support: MetadataSupport) throws {
        // Resuming a walk sorted by date added filters on it, so a sort
        // PhotoKit cannot also filter by could not go past its first page.
        if query.asset.sort == .added, !(support.addedDateSort && support.addedDateFilter) {
            throw PhotoCTLError.unsupported(
                support.addedDate
                    ? "PhotoKit on this Mac cannot sort by date added. Use --sort date or --sort modified."
                    : "Sorting by date added needs macOS 26 or later. Use --sort date or --sort modified."
            )
        }
        if query.asset.usesAddedRange, !support.addedDate {
            throw PhotoCTLError.unsupported("--added-since and --added-until need macOS 26 or later.")
        }
        if query.keyword != nil, !support.extendedMetadata {
            throw PhotoCTLError.unsupported("--keyword needs macOS 27 or later, where PhotoKit publishes keywords.")
        }
    }

    /// Whether every asset read has to be tested one at a time, which is
    /// what the scan budget bounds. Otherwise PhotoKit's predicate did the
    /// filtering and every asset read is a row.
    public static func scans(_ query: SearchQuery, support: MetadataSupport) -> Bool {
        query.asset.usesPostFetchFilter
            || query.usesLocationFilter
            || query.usesTextScan
            || query.keyword != nil
            || query.usesVision
            || (query.asset.usesAddedRange && !support.addedDateFilter)
    }

    /// Everything but Vision: the snapshot matches the query.
    public static func matches(_ snapshot: AssetSnapshot, query: SearchQuery, textMatched: Bool) -> Bool {
        guard AssetFilter.matches(snapshot, query: query.asset) else { return false }
        if let keyword = query.keyword, !AssetFilter.hasKeyword(snapshot, keyword) { return false }
        if !textMatched, let text = query.text, !text.isEmpty, !AssetFilter.matchesSearch(snapshot, text: text) {
            return false
        }
        return Geo.contains(snapshot.location, near: query.near, radiusKilometers: query.radiusKilometers)
    }

    /// Run the walk for one call. A cursor page reads `limit` rows from
    /// where the last page stopped. An offset page reads the first
    /// `offset + limit` rows, capped at `AssetQuery.maxLimit`, and the
    /// caller drops the first `offset`.
    public static func walk<Asset, Row>(
        query: SearchQuery,
        phases: [WalkPhase<Candidate<Asset>>],
        start: PagePosition?,
        scan: Bool,
        interrupt: () -> PageStop? = { nil },
        admit: (Candidate<Asset>) throws -> Row?
    ) throws -> PagedWalkResult<Row> {
        let limit = query.asset.paged
            ? query.asset.limit
            : min(AssetQuery.maxLimit, query.asset.offset + query.asset.limit)
        return try PagedWalk.run(
            phases: phases,
            from: start,
            limit: limit,
            budget: scan ? AssetQuery.maxScan : nil,
            interrupt: interrupt,
            admit: admit
        )
    }

    /// The rows this call returns: all of a cursor page, or an offset page
    /// without its first `offset` rows.
    public static func visible<Row>(_ rows: [Row], query: SearchQuery) -> [Row] {
        query.asset.paged ? rows : Array(rows.dropFirst(max(0, query.asset.offset)))
    }

    /// An offset page, with the report that says whether the walk stopped
    /// at the scan cap, and how many images Vision could not read when the
    /// query has a Vision filter. `candidates` is paid only on a cut answer.
    public static func list<Row>(
        _ rows: [AssetRow],
        result: PagedWalkResult<Row>,
        query: SearchQuery,
        unreadable: Int? = nil,
        candidates: () -> Int
    ) -> AssetListResult {
        // Stopping for time or at the Vision cap cuts the answer as surely
        // as the scan budget does.
        let cut = result.stoppedBy != .end && result.stoppedBy != .limit
        return AssetListResult(
            rows: rows,
            scan: ScanReport(
                truncated: cut,
                scanned: result.scanned,
                scanLimit: AssetQuery.maxScan,
                candidates: cut ? candidates() : nil,
                returned: rows.count,
                unreadable: unreadable,
                unreadableNote: unreadable.flatMap { unreadableNote($0, allowNetwork: query.allowNetwork) }
            )
        )
    }

    /// What to say about images Vision could not read. Nil when it read
    /// them all. A cursor page and an offset page say the same thing.
    static func unreadableNote(_ unreadable: Int, allowNetwork: Bool) -> String? {
        guard unreadable > 0 else { return nil }
        return allowNetwork
            ? "\(unreadable) image(s) could not be read even with iCloud allowed; they are unknown, not misses."
            : "\(unreadable) image(s) are not on this Mac at a readable size, so they are unknown, not misses. Pass --icloud to download and read them."
    }

    /// A cursor page, with its continuation and how much it read.
    public static func page<Row>(
        _ rows: [AssetRow],
        result: PagedWalkResult<Row>,
        query: SearchQuery,
        verb: String,
        library: String,
        scan: Bool,
        vision: (read: Int, unreadable: Int)? = nil
    ) throws -> AssetPage {
        let next = try result.next.map { try query.cursor(verb: verb, library: library, position: $0) }
        let note = vision.flatMap { unreadableNote($0.unreadable, allowNetwork: query.allowNetwork) }
        return AssetPage(
            items: rows,
            nextCursor: next,
            coverage: PageCoverage(
                scanned: result.scanned,
                scanLimit: scan ? AssetQuery.maxScan : nil,
                stoppedBy: result.stoppedBy.rawValue,
                complete: next == nil,
                through: DateParser.isoString(result.through),
                imagesRead: vision?.read,
                unreadable: vision?.unreadable,
                note: note
            )
        )
    }
}
