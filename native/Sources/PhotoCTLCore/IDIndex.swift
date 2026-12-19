import Foundation

/// Host-persisted incrementing PhotoCTL ids. Numeric ids are never reused.
public struct IDIndexRecord: Sendable, Equatable, Codable {
    public var nextId: Int
    public var byLocalIdentifier: [String: Int]
    public var byNumericId: [String: String]
    public var cloudToLocal: [String: String]
    public var generation: Int

    public static let empty = IDIndexRecord(
        nextId: 1,
        byLocalIdentifier: [:],
        byNumericId: [:],
        cloudToLocal: [:],
        generation: 1
    )

    /// The highest `nextId` the host accepts. PhotoCTL hands out one numeric
    /// id per Photos object it has ever seen, so a billion is far past any
    /// real library: a larger value means the file was damaged or crafted,
    /// not written by the host. Refusing it is also what stops `assign` from
    /// overflowing `Int`, which traps and kills the process.
    public static let maximumNextId = 1_000_000_000

    /// False when `nextId` can neither be handed out nor incremented safely.
    public var nextIdIsInRange: Bool {
        nextId >= 1 && nextId <= Self.maximumNextId
    }

    public init(
        nextId: Int = 1,
        byLocalIdentifier: [String: Int] = [:],
        byNumericId: [String: String] = [:],
        cloudToLocal: [String: String] = [:],
        generation: Int = 1
    ) {
        self.nextId = nextId
        self.byLocalIdentifier = byLocalIdentifier
        self.byNumericId = byNumericId
        self.cloudToLocal = cloudToLocal
        self.generation = generation
    }

    enum CodingKeys: String, CodingKey {
        case nextId, byLocalIdentifier, byNumericId, cloudToLocal, generation
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        nextId = try container.decode(Int.self, forKey: .nextId)
        byLocalIdentifier = try container.decode([String: Int].self, forKey: .byLocalIdentifier)
        byNumericId = try container.decode([String: String].self, forKey: .byNumericId)
        cloudToLocal = try container.decodeIfPresent([String: String].self, forKey: .cloudToLocal) ?? [:]
        generation = try container.decodeIfPresent(Int.self, forKey: .generation) ?? 1
    }

    @discardableResult
    public mutating func assign(_ localIdentifier: String, cloudIdentifier: String? = nil) throws -> Int {
        try assignReportingChange(localIdentifier, cloudIdentifier: cloudIdentifier).id
    }

    /// `assign`, plus whether the record changed. Finding that out by
    /// comparing the record before and after cost time in proportion to the
    /// whole index, once per row a listing returned.
    public mutating func assignReportingChange(
        _ localIdentifier: String,
        cloudIdentifier: String? = nil
    ) throws -> (id: Int, changed: Bool) {
        if let existing = byLocalIdentifier[localIdentifier] {
            let changed = registerCloudAlias(cloudIdentifier, localIdentifier: localIdentifier)
            return (existing, changed)
        }
        guard nextIdIsInRange else {
            throw PhotoCTLError.hostUnhealthy(
                "PhotoCTL's id index cannot hand out another numeric id: nextId "
                    + "\(nextId) is outside 1...\(Self.maximumNextId)."
            )
        }
        let assigned = nextId
        nextId += 1
        byLocalIdentifier[localIdentifier] = assigned
        byNumericId[String(assigned)] = localIdentifier
        registerCloudAlias(cloudIdentifier, localIdentifier: localIdentifier)
        return (assigned, true)
    }

    /// Records the alias and says whether it was new. An alias that is
    /// already there is left alone, so the write never copies the map.
    @discardableResult
    public mutating func registerCloudAlias(_ cloudIdentifier: String?, localIdentifier: String) -> Bool {
        guard let cloudIdentifier, !cloudIdentifier.isEmpty,
              cloudToLocal[cloudIdentifier] != localIdentifier
        else { return false }
        cloudToLocal[cloudIdentifier] = localIdentifier
        return true
    }

    public func localIdentifier(for token: String) -> String? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if let local = byNumericId[trimmed] { return local }
        if byLocalIdentifier[trimmed] != nil { return trimmed }
        if let local = cloudToLocal[trimmed] { return local }
        if Int(trimmed) != nil { return nil }
        return trimmed
    }
}

/// One wording for a damaged id index, because the error the host returns and
/// the `id_index` check in `photoctl doctor` must describe the same repair.
public enum IDIndexDamage {
    public static func message(path: String, detail: String) -> String {
        let trimmed = detail.trimmingCharacters(in: .whitespaces)
        let sentence = trimmed.hasSuffix(".") ? trimmed : trimmed + "."
        return "PhotoCTL's id index at \(path) \(sentence) Every hosted read "
            + "fails until it is repaired. Restore the file from a backup, or "
            + "move it aside and let PhotoCTL rebuild it on the next read — "
            + "rebuilding assigns new numeric ids, so 1, 2, 3 will name "
            + "different photos than the ones you have stored."
    }
}

public final class IDIndex: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var record: IDIndexRecord
    private var dirty = false

    public init(url: URL? = nil) throws {
        self.url = url ?? SupportPaths.idIndexURL()
        let folder = self.url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: self.url.path) {
            record = try Self.load(from: self.url)
            if record.generation < 1 { record.generation = 1 }
            // Backfill a missing or stale sidecar, but a read never depends
            // on it: rewriting it on every start made every hosted read
            // fail on a full disk, with a message that named nothing.
            if Self.readGenerationSidecar(for: self.url) != record.generation {
                try? Self.writeGenerationSidecar(for: self.url, generation: record.generation)
            }
        } else {
            // The new generation reaches the sidecar with the first write of
            // the index. Writing it here counted every host start as another
            // rebuild while no id had been handed out, and doctor then warned
            // that ids had moved when none ever existed.
            let previous = Self.readGenerationSidecar(for: self.url) ?? 0
            var created = IDIndexRecord.empty
            created.generation = previous > 0 ? previous + 1 : 1
            record = created
        }
    }

    /// Assigns in memory and marks the index dirty. The file is written by
    /// `flush()` at the end of the host request, not once per asset: the
    /// record holds every id ever handed out, so persisting per assign made
    /// a listing rewrite the whole file once per row.
    public func assign(_ localIdentifier: String, cloudIdentifier: String? = nil) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        let result = try record.assignReportingChange(localIdentifier, cloudIdentifier: cloudIdentifier)
        if result.changed { dirty = true }
        return result.id
    }

    /// Writes the index if anything changed since the last write. Callers run
    /// this once per host request, before the response frame goes out, so an
    /// id that reached a caller is always on disk.
    public func flush() throws {
        lock.lock()
        defer { lock.unlock() }
        guard dirty else { return }
        try persistLocked()
        dirty = false
    }

    /// Return IDs only after their mapping is durable. Otherwise a restart
    /// could assign an ID already returned to a different asset.
    public func persisting<T>(_ read: () throws -> T) throws -> T {
        // Ambiguous-name errors can carry IDs too, so persist before throwing them.
        let result = Result { try read() }
        do {
            try flush()
        } catch {
            throw PhotoCTLError.hostUnhealthy("Could not save PhotoCTL's id index at \(url.path). No new IDs were returned. Check available disk space and folder permissions.")
        }
        return try result.get()
    }

    /// Test and diagnostic hook: true when ids are held only in memory.
    public var hasUnwrittenChanges: Bool {
        lock.lock()
        defer { lock.unlock() }
        return dirty
    }

    public func resolve(_ token: String) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        if let local = record.localIdentifier(for: token) {
            return local
        }
        throw PhotoCTLError.notFound("Unknown numeric id \(token).")
    }

    public func resolveIfMapped(_ token: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if let local = record.byNumericId[trimmed] { return local }
        if record.byLocalIdentifier[trimmed] != nil { return trimmed }
        return record.cloudToLocal[trimmed]
    }

    public func snapshot() -> IDIndexRecord {
        lock.lock()
        defer { lock.unlock() }
        return record
    }

    private func persistLocked() throws {
        // Compact: this file is a machine index, and pretty printing plus key
        // sorting cost real time once it holds tens of thousands of assets.
        let encoder = JSONEncoder()
        let data = try encoder.encode(record)
        try data.write(to: url, options: [.atomic])
        try Self.writeGenerationSidecar(for: url, generation: record.generation)
    }

    /// Reads the index the way every hosted command needs it. A damaged file
    /// must name itself and its repair here: before this, the decode error
    /// escaped to the socket layer and reached the caller as the anonymous
    /// "The data couldn't be read because it isn't in the correct format."
    private static func load(from url: URL) throws -> IDIndexRecord {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw PhotoCTLError.hostUnhealthy(
                IDIndexDamage.message(
                    path: url.path,
                    detail: "could not be read: \(error.localizedDescription)"
                )
            )
        }
        let decoded: IDIndexRecord
        do {
            decoded = try JSONDecoder().decode(IDIndexRecord.self, from: data)
        } catch {
            throw PhotoCTLError.hostUnhealthy(
                IDIndexDamage.message(
                    path: url.path,
                    detail: "is not valid id-index JSON: \(decodeDetail(error))"
                )
            )
        }
        // An out-of-range `nextId` was clamped to 1, which silently reassigns
        // ids people have stored, or left alone, which trapped the process on
        // the next assignment. A damaged count is damage: say so.
        guard decoded.nextIdIsInRange else {
            throw PhotoCTLError.hostUnhealthy(
                IDIndexDamage.message(
                    path: url.path,
                    detail: "has nextId \(decoded.nextId), outside 1...\(IDIndexRecord.maximumNextId)"
                )
            )
        }
        guard decoded.byLocalIdentifier.count == decoded.byNumericId.count,
              decoded.byLocalIdentifier.allSatisfy({ local, id in
                  !local.isEmpty && id > 0 && id < decoded.nextId && decoded.byNumericId[String(id)] == local
              }) else {
            throw PhotoCTLError.hostUnhealthy(IDIndexDamage.message(
                path: url.path, detail: "contains conflicting numeric ID mappings"))
        }
        return decoded
    }

    private static func decodeDetail(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return error.localizedDescription }
        switch decoding {
        case .keyNotFound(let key, _):
            return "key \(key.stringValue) is missing"
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
        @unknown default:
            return error.localizedDescription
        }
    }

    private static func generationURL(for indexURL: URL) -> URL {
        indexURL.deletingLastPathComponent().appendingPathComponent(SupportPaths.idIndexGenerationFileName)
    }

    private static func readGenerationSidecar(for indexURL: URL) -> Int? {
        let sidecar = generationURL(for: indexURL)
        guard let text = try? String(contentsOf: sidecar, encoding: .utf8) else { return nil }
        guard let generation = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              generation > 0, generation < Int.max else { return nil }
        return generation
    }

    private static func writeGenerationSidecar(for indexURL: URL, generation: Int) throws {
        let sidecar = generationURL(for: indexURL)
        try FileManager.default.createDirectory(at: sidecar.deletingLastPathComponent(), withIntermediateDirectories: true)
        try String(generation).write(to: sidecar, atomically: true, encoding: .utf8)
    }
}
