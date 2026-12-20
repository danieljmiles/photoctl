import Foundation

// A resumable walk over the library, newest first.
//
// Offset paging stopped at the first `AssetQuery.maxLimit` matches, and a
// filtered walk stopped after `AssetQuery.maxScan` assets with no way to go
// on. A page of this walk ends with a cursor instead: the sort date of the
// last asset it read, plus the assets it read at exactly that date. The next
// page fetches everything at or before that date and skips those few. It
// needs nothing from PhotoKit's order among equal dates, so no asset is read
// twice and none is skipped while the library stays as it was.
//
// A query reads its sources in phases. `recent` has one phase, the library.
// `search TEXT` has three: the asset the text names, the albums whose title
// matches, then the filename scan. The sources of one phase are merged
// newest first. A phase may exclude assets an earlier phase owns, so a row
// is returned once, in its first phase.

/// One asset as the walk sees it: its sort date, its identity, and whatever
/// the caller needs to turn it into a row.
public struct WalkItem<Element> {
    public let date: Date?
    public let key: String
    public let element: Element

    public init(date: Date?, key: String, element: Element) {
        self.date = date
        self.key = key
        self.element = element
    }
}

/// One ordered stream: a PhotoKit fetch, or a fake's array.
public struct WalkSource<Element> {
    /// Dated items at or before `bound` (every dated item when nil), newest
    /// first. An undated item met here is skipped; `undated` returns it.
    public let dated: (Date?) -> AnyIterator<WalkItem<Element>>
    /// Items with no sort date, in an order that holds while the library
    /// does not change.
    public let undated: () -> AnyIterator<WalkItem<Element>>

    public init(
        dated: @escaping (Date?) -> AnyIterator<WalkItem<Element>>,
        undated: @escaping () -> AnyIterator<WalkItem<Element>>
    ) {
        self.dated = dated
        self.undated = undated
    }

    /// A source over items already in memory. The fake library uses it, and
    /// so does the one asset a search names.
    public static func array(_ items: [WalkItem<Element>]) -> WalkSource<Element> {
        let dated = items.filter { $0.date != nil }.enumerated().sorted { lhs, rhs in
            if lhs.element.date! != rhs.element.date! { return lhs.element.date! > rhs.element.date! }
            return lhs.offset < rhs.offset
        }.map(\.element)
        let undated = items.filter { $0.date == nil }
        return WalkSource(
            dated: { bound in
                AnyIterator(dated.lazy.filter { bound == nil || $0.date! <= bound! }.makeIterator())
            },
            undated: { AnyIterator(undated.makeIterator()) }
        )
    }
}

/// Sources read together, newest first across all of them.
public struct WalkPhase<Element> {
    public var sources: [WalkSource<Element>]
    /// Keys an earlier phase returns, skipped here without spending budget.
    /// Asked for only when the walk reaches this phase.
    public var excluded: () -> Set<String>

    public init(sources: [WalkSource<Element>], excluded: @escaping () -> Set<String> = { [] }) {
        self.sources = sources
        self.excluded = excluded
    }
}

/// Where a walk stopped, and so where the next page starts.
public struct PagePosition: Sendable, Equatable {
    public var phase: Int
    public var region: PageCursor.Region
    /// The sort date of the last item read. Nil in the undated region.
    public var date: Date?
    /// Hashed keys of the items read at exactly `date`.
    public var ties: Set<String>
    /// Undated region only: how many items the merge had handed out when
    /// the walk stopped. Undated items have no date to resume from, and a
    /// list of every one read would grow without bound, so the next page
    /// replays that many from the region's fixed order instead.
    public var consumed: Int

    public init(
        phase: Int = 0,
        region: PageCursor.Region = .dated,
        date: Date? = nil,
        ties: Set<String> = [],
        consumed: Int = 0
    ) {
        self.phase = phase
        self.region = region
        self.date = date
        self.ties = ties
        self.consumed = consumed
    }
}

/// Why a page ended.
public enum PageStop: String, Sendable, Codable {
    /// The page holds `limit` rows.
    case limit
    /// The walk read its budget of assets for one call.
    case scanLimit
    /// The call was about to run out of time.
    case time
    /// The walk read its budget of images for Vision.
    case visionLimit
    /// Nothing is left to read.
    case end
}

public struct PagedWalkResult<Row> {
    public var rows: [Row]
    /// Nil when the walk read everything.
    public var next: PagePosition?
    public var scanned: Int
    public var stoppedBy: PageStop
    /// The sort date of the last dated item read.
    public var through: Date?
}

public enum PagedWalk {
    /// Read from `start` (the top when nil) until the page holds `limit`
    /// rows, `budget` items have been read, `interrupt` says stop, or
    /// nothing is left. `admit` turns an item into a row, or nil when it
    /// does not match. Items skipped as already read, or excluded by their
    /// phase, spend no budget.
    public static func run<Element, Row>(
        phases: [WalkPhase<Element>],
        from start: PagePosition?,
        limit: Int,
        budget: Int?,
        interrupt: () -> PageStop? = { nil },
        admit: (Element) throws -> Row?
    ) throws -> PagedWalkResult<Row> {
        var rows: [Row] = []
        var scanned = 0
        var seen = Set<String>()
        var through: Date?
        var position = start ?? PagePosition()
        var phaseIndex = start?.phase ?? 0
        var region = start?.region ?? .dated
        var bound: Date? = region == .dated ? start?.date : nil
        var stop = PageStop.end
        var remaining: Merge<Element>?

        walk: while phaseIndex < phases.count {
            let phase = phases[phaseIndex]
            let excluded = phase.excluded()
            var merge = Merge(phase: phase, region: region, bound: bound)
            var pulled = 0
            if let start, region == .undated, phaseIndex == start.phase, start.region == .undated {
                // Replay what earlier pages read here. Their keys go into
                // `seen`, so the same asset met again from another source
                // later in the region is still skipped.
                while pulled < start.consumed, let item = merge.next() {
                    pulled += 1
                    seen.insert(item.key)
                }
            }
            while let item = merge.next() {
                pulled += 1
                if seen.contains(item.key) || excluded.contains(item.key) { continue }
                let hashed = PageCursor.hash(item.key)
                if let start, region == .dated, phaseIndex == start.phase, start.region == .dated,
                   item.date == start.date, start.ties.contains(hashed)
                {
                    continue
                }
                if let reason = interrupt() {
                    stop = reason
                    break walk
                }
                if let budget, scanned >= budget {
                    stop = .scanLimit
                    break walk
                }
                scanned += 1
                seen.insert(item.key)
                if region == .undated {
                    position = PagePosition(phase: phaseIndex, region: .undated, consumed: pulled)
                } else if position.phase == phaseIndex, position.region == region, position.date == item.date {
                    position.ties.insert(hashed)
                } else {
                    position = PagePosition(phase: phaseIndex, region: region, date: item.date, ties: [hashed])
                }
                if let date = item.date { through = date }
                if let row = try admit(item.element) {
                    rows.append(row)
                    if rows.count >= limit {
                        stop = .limit
                        remaining = merge
                        break walk
                    }
                }
            }
            if region == .dated {
                region = .undated
            } else {
                phaseIndex += 1
                region = .dated
            }
            bound = nil
        }

        var next: PagePosition? = stop == .end ? nil : position
        // A full page that happened to take the last item would hand back a
        // cursor to an empty page. Look ahead before offering one.
        if stop == .limit, let remaining, !remaining.hasMore(),
           !laterItemsExist(phases: phases, after: position)
        {
            next = nil
        }
        return PagedWalkResult(rows: rows, next: next, scanned: scanned, stoppedBy: next == nil ? .end : stop, through: through)
    }

    /// Whether any region after `position` holds an item. Exclusions are not
    /// applied, so this can answer yes for a phase that turns out empty; the
    /// page after it then ends with nothing, which is still correct.
    private static func laterItemsExist<Element>(phases: [WalkPhase<Element>], after position: PagePosition) -> Bool {
        var phaseIndex = position.phase
        var region = position.region
        while true {
            if region == .dated {
                region = .undated
            } else {
                phaseIndex += 1
                region = .dated
            }
            guard phaseIndex < phases.count else { return false }
            if Merge(phase: phases[phaseIndex], region: region, bound: nil).hasMore() { return true }
        }
    }
}

/// The sources of one phase merged newest first.
private struct Merge<Element> {
    private var iterators: [AnyIterator<WalkItem<Element>>]
    private var heads: [WalkItem<Element>?]
    private let dated: Bool

    init(phase: WalkPhase<Element>, region: PageCursor.Region, bound: Date?) {
        dated = region == .dated
        iterators = phase.sources.map { region == .dated ? $0.dated(bound) : $0.undated() }
        heads = Array(repeating: nil, count: iterators.count)
        for index in iterators.indices {
            heads[index] = pull(index)
        }
    }

    private mutating func pull(_ index: Int) -> WalkItem<Element>? {
        while let item = iterators[index].next() {
            // The dated region never returns an undated item; the undated
            // region reads those.
            if dated, item.date == nil { continue }
            return item
        }
        return nil
    }

    func hasMore() -> Bool {
        heads.contains { $0 != nil }
    }

    mutating func next() -> WalkItem<Element>? {
        var chosen: Int?
        for index in heads.indices {
            guard let head = heads[index] else { continue }
            guard let current = chosen, let best = heads[current] else {
                chosen = index
                continue
            }
            if dated, let date = head.date, let bestDate = best.date, date > bestDate {
                chosen = index
            }
        }
        guard let chosen, let item = heads[chosen] else { return nil }
        heads[chosen] = pull(chosen)
        return item
    }
}

/// A page's continuation, as the opaque token a caller passes back.
///
/// It records which query it belongs to, which library, where the walk
/// stopped, and the date window the first page resolved, so `--days 7`
/// keeps meaning the same seven days on every page. A checksum makes a
/// damaged token fail as invalid instead of resuming somewhere else.
public struct PageCursor: Sendable, Equatable {
    public enum Region: String, Sendable {
        case dated = "d"
        case undated = "u"
    }

    public static let version = 1
    /// The most items one cursor can record as read at its date.
    public static let maxTies = 1000
    /// The value that asks for a first page.
    public static let start = "start"

    public var verb: String
    public var fingerprint: String
    public var library: String
    public var position: PagePosition
    /// createdAfter, createdBefore, addedAfter, addedBefore.
    public var window: [Date?]

    public init(verb: String, fingerprint: String, library: String, position: PagePosition, window: [Date?]) {
        self.verb = verb
        self.fingerprint = fingerprint
        self.library = library
        self.position = position
        self.window = window
    }

    /// FNV-1a, 64 bits, as hex. Stable across processes, unlike `Hasher`.
    public static func hash(_ text: String) -> String {
        var value: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            value ^= UInt64(byte)
            value = value &* 0x0000_0100_0000_01b3
        }
        let hex = String(value, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    public func encoded() throws -> String {
        guard position.ties.count <= Self.maxTies else {
            throw PhotoCTLError.unsupported(
                "More than \(Self.maxTies) assets share one date, so a page cannot end among them. Narrow the query with dates or a type."
            )
        }
        let object: [String: Any] = [
            "v": Self.version,
            "verb": verb,
            "fp": fingerprint,
            "lib": library,
            "p": position.phase,
            "r": position.region.rawValue,
            "d": position.date.map { String($0.timeIntervalSinceReferenceDate) } ?? NSNull(),
            "t": position.ties.sorted(),
            "n": position.consumed,
            "w": window.map { date -> Any in date.map { String($0.timeIntervalSinceReferenceDate) } ?? NSNull() },
        ]
        let body = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return Self.base64URL(body) + "." + Self.hash(String(decoding: body, as: UTF8.self))
    }

    public static func decode(_ token: String) throws -> PageCursor {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let body = data(base64URL: String(parts[0])) else {
            throw PhotoCTLError.invalidCursor("it is not a PhotoCTL cursor. Pass the nextCursor a page returned, or start.")
        }
        guard hash(String(decoding: body, as: UTF8.self)) == parts[1] else {
            throw PhotoCTLError.invalidCursor("it was changed or cut short. Pass the nextCursor exactly as a page returned it.")
        }
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              object["v"] as? Int == version,
              let verb = object["verb"] as? String,
              let fingerprint = object["fp"] as? String,
              let library = object["lib"] as? String,
              let phase = object["p"] as? Int, phase >= 0,
              let regionRaw = object["r"] as? String, let region = Region(rawValue: regionRaw),
              let ties = object["t"] as? [String], ties.count <= maxTies,
              let consumed = object["n"] as? Int, consumed >= 0,
              let window = object["w"] as? [Any], window.count == 4
        else {
            throw PhotoCTLError.invalidCursor("it comes from a different PhotoCTL version. Start again with --cursor start.")
        }
        let date = try decodeDate(object["d"])
        return PageCursor(
            verb: verb,
            fingerprint: fingerprint,
            library: library,
            position: PagePosition(phase: phase, region: region, date: date, ties: Set(ties), consumed: consumed),
            window: try window.map(decodeDate)
        )
    }

    /// Refuse a cursor that belongs to another command, another query, or
    /// another library.
    public func check(verb: String, fingerprint: String, library: String) throws {
        guard self.verb == verb else {
            throw PhotoCTLError.invalidCursor("it belongs to `\(self.verb)`, not `\(verb)`.")
        }
        guard self.fingerprint == fingerprint else {
            throw PhotoCTLError.invalidCursor("it belongs to a query with different filters. Repeat the first page's filters exactly, changing only --limit.")
        }
        guard self.library == library else {
            throw PhotoCTLError.staleCursor("The library changed under it: another library is open, or its oldest photo is gone.")
        }
    }

    private static func decodeDate(_ value: Any?) throws -> Date? {
        if value == nil || value is NSNull { return nil }
        guard let text = value as? String, let seconds = Double(text), seconds.isFinite else {
            throw PhotoCTLError.invalidCursor("it holds a date PhotoCTL did not write.")
        }
        return Date(timeIntervalSinceReferenceDate: seconds)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func data(base64URL text: String) -> Data? {
        guard !text.isEmpty, text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            return nil
        }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        return Data(base64Encoded: base64)
    }
}

/// How much of the library a page read, so a page is never mistaken for
/// the whole answer.
public struct PageCoverage: Sendable, Equatable, Codable {
    /// Assets this page read.
    public var scanned: Int
    /// The most assets one page reads when filters must test each one; nil
    /// when PhotoKit's own predicate did all the filtering.
    public var scanLimit: Int?
    /// `limit`, `scanLimit`, `time`, `visionLimit`, or `end`.
    public var stoppedBy: String
    /// True only when nothing is left to read.
    public var complete: Bool
    /// The sort date of the last asset read. A text search walks in phases
    /// (ids, albums, names), so this covers only the phase it stopped in.
    public var through: String?
    /// Images Vision read on this page.
    public var imagesRead: Int?
    /// Images Vision could not read, most often an original only in iCloud.
    /// They are not misses: nobody knows what they contain.
    public var unreadable: Int?
    /// What to do about the unreadable ones, when something can be done.
    public var note: String?

    public init(
        scanned: Int,
        scanLimit: Int? = nil,
        stoppedBy: String,
        complete: Bool,
        through: String? = nil,
        imagesRead: Int? = nil,
        unreadable: Int? = nil,
        note: String? = nil
    ) {
        self.scanned = scanned
        self.scanLimit = scanLimit
        self.stoppedBy = stoppedBy
        self.complete = complete
        self.through = through
        self.imagesRead = imagesRead
        self.unreadable = unreadable
        self.note = note
    }
}

/// One page of `recent`, `search`, or `favorites` read with `--cursor`.
public struct AssetPage: Sendable, Equatable, Codable {
    public var items: [AssetRow]
    public var count: Int
    /// Pass back as `--cursor` for the next page. Absent on the last page.
    public var nextCursor: String?
    public var coverage: PageCoverage

    public init(items: [AssetRow], nextCursor: String?, coverage: PageCoverage) {
        self.items = items
        self.count = items.count
        self.nextCursor = nextCursor
        self.coverage = coverage
    }
}

extension SearchQuery {
    /// Resolve `--cursor` for `verb`: nil position for `start`, or the
    /// decoded position once the cursor proves it belongs here. A cursor
    /// also pins the date window its first page resolved.
    public mutating func resumePosition(verb: String, library: String) throws -> PagePosition? {
        guard let token = asset.cursor, token != PageCursor.start else { return nil }
        let cursor = try PageCursor.decode(token)
        try cursor.check(verb: verb, fingerprint: PageCursor.hash(fingerprint), library: library)
        asset.createdAfter = cursor.window[0]
        asset.createdBefore = cursor.window[1]
        asset.addedAfter = cursor.window[2]
        asset.addedBefore = cursor.window[3]
        return cursor.position
    }

    /// The token for the page after one that stopped at `position`.
    public func cursor(verb: String, library: String, position: PagePosition) throws -> String {
        try PageCursor(
            verb: verb,
            fingerprint: PageCursor.hash(fingerprint),
            library: library,
            position: position,
            window: [asset.createdAfter, asset.createdBefore, asset.addedAfter, asset.addedBefore]
        ).encoded()
    }
}
