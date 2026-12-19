import Foundation
import Testing
import PhotoCTLCore

struct IDIndexTests {
    @Test func aReadCannotReturnIDsThatWereNotSaved() throws {
        let url = Self.scratchURL()
        let index = try IDIndex(url: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        #expect(throws: PhotoCTLError.self) {
            try index.persisting { try index.assign("asset/new") }
        }
        #expect(index.hasUnwrittenChanges)
    }

    @Test func conflictingMappingsCannotReassignAnExistingID() throws {
        let url = Self.scratchURL()
        var record = Self.populatedRecord()
        record.nextId = 1
        try Self.write(record, to: url)
        #expect(throws: PhotoCTLError.self) { try IDIndex(url: url) }
        record.nextId = 2
        record.byNumericId["1"] = "asset/someone-else"
        try Self.write(record, to: url)
        #expect(throws: PhotoCTLError.self) { try IDIndex(url: url) }
    }

    @Test func neverReusesNumericIds() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("photoctl-id-\(UUID().uuidString)")
            .appendingPathComponent("id-index.json")
        let index = try IDIndex(url: url)
        #expect(try index.assign("asset/a") == 1)
        #expect(try index.assign("asset/b") == 2)
        #expect(try index.assign("asset/a", cloudIdentifier: "cloud/a") == 1)
        #expect(try index.resolve("1") == "asset/a")
        #expect(try index.resolve("cloud/a") == "asset/a")
        #expect(index.snapshot().nextId == 3)
        #expect(index.hasUnwrittenChanges)
        try index.flush()
        #expect(!index.hasUnwrittenChanges)

        let reloaded = try IDIndex(url: url)
        #expect(try reloaded.assign("asset/c") == 3)
        #expect(reloaded.snapshot().nextId == 4)
        #expect(reloaded.snapshot().byNumericId["1"] == "asset/a")
        #expect(reloaded.snapshot().generation == 1)
    }

    @Test func wipingIndexIncrementsGeneration() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("photoctl-id-\(UUID().uuidString)")
        let url = folder.appendingPathComponent("id-index.json")
        let first = try IDIndex(url: url)
        #expect(try first.assign("asset/a") == 1)
        try first.flush()
        try FileManager.default.removeItem(at: url)
        let second = try IDIndex(url: url)
        #expect(second.snapshot().generation == 2)
        #expect(try second.assign("asset/other") == 1)
    }

    /// The host opens the index at its first hosted command. While no id
    /// had been handed out, every start wrote generation + 1, so a new user
    /// who ran `stats` and restarted the host was told their ids had moved.
    @Test func startsThatHandOutNoIdsAreNotRebuilds() throws {
        let url = Self.scratchURL()
        for _ in 1...3 {
            let index = try IDIndex(url: url)
            #expect(index.snapshot().generation == 1)
        }
        let index = try IDIndex(url: url)
        _ = try index.assign("asset/a")
        try index.flush()
        let sidecar = url.deletingLastPathComponent().appendingPathComponent("id-index.generation")
        #expect(try String(contentsOf: sidecar, encoding: .utf8) == "1")
    }

    /// Reading ids must not need a disk write. Rewriting the sidecar at every
    /// start made every hosted read fail when it could not be written.
    @Test func anUnwritableSidecarDoesNotStopTheIndexFromLoading() throws {
        let url = Self.scratchURL()
        try Self.write(Self.populatedRecord(), to: url)
        let sidecar = url.deletingLastPathComponent().appendingPathComponent("id-index.generation")
        // A folder where the file should be: nothing can be written there.
        try FileManager.default.createDirectory(at: sidecar, withIntermediateDirectories: true)
        let index = try IDIndex(url: url)
        #expect(try index.resolve("1") == "asset/a")
    }

    @Test func aMissingSidecarIsBackfilledFromTheIndex() throws {
        let url = Self.scratchURL()
        var record = Self.populatedRecord()
        record.generation = 3
        try Self.write(record, to: url)
        _ = try IDIndex(url: url)
        let sidecar = url.deletingLastPathComponent().appendingPathComponent("id-index.generation")
        #expect(try String(contentsOf: sidecar, encoding: .utf8) == "3")
    }

    @Test func assignSaysWhetherTheRecordChanged() throws {
        var record = IDIndexRecord.empty
        let calls: [(String, String?)] = [
            ("asset/a", nil),
            ("asset/a", nil),
            ("asset/a", "cloud/a"),
            ("asset/a", "cloud/a"),
            // The same cloud id now naming another asset is a change, both ways.
            ("asset/b", "cloud/a"),
            ("asset/a", "cloud/a"),
            ("asset/a", ""),
        ]
        var seen: [String] = []
        for (local, cloud) in calls {
            let result = try record.assignReportingChange(local, cloudIdentifier: cloud)
            seen.append("\(result.id) \(result.changed)")
        }
        #expect(seen == ["1 true", "1 false", "1 true", "1 false", "2 true", "1 true", "1 false"])
    }

    @Test func aNewAliasForAKnownAssetIsWritten() throws {
        let url = Self.scratchURL()
        let index = try IDIndex(url: url)
        _ = try index.assign("asset/a")
        try index.flush()
        _ = try index.assign("asset/a", cloudIdentifier: "cloud/a")
        #expect(index.hasUnwrittenChanges)
        try index.flush()
        #expect(try IDIndex(url: url).resolve("cloud/a") == "asset/a")
    }

    @Test func unknownNumericIdFails() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("photoctl-id-\(UUID().uuidString).json")
        let index = try IDIndex(url: url)
        do {
            _ = try index.resolve("9")
            Issue.record("expected not_found")
        } catch let error as PhotoCTLError {
            #expect(error.code == "not_found")
        }
    }

    @Test func assignDoesNotWriteUntilFlush() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("photoctl-id-\(UUID().uuidString)")
            .appendingPathComponent("id-index.json")
        let index = try IDIndex(url: url)
        _ = try index.assign("asset/a")
        #expect(!FileManager.default.fileExists(atPath: url.path))
        try index.flush()
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func repeatedAssignOfKnownIdentifierStaysClean() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("photoctl-id-\(UUID().uuidString)")
            .appendingPathComponent("id-index.json")
        let index = try IDIndex(url: url)
        _ = try index.assign("asset/a", cloudIdentifier: "cloud/a")
        try index.flush()
        _ = try index.assign("asset/a", cloudIdentifier: "cloud/a")
        #expect(!index.hasUnwrittenChanges)
    }

    @Test func flushIsIdempotentAndPreservesIds() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("photoctl-id-\(UUID().uuidString)")
            .appendingPathComponent("id-index.json")
        let index = try IDIndex(url: url)
        for number in 1...50 {
            #expect(try index.assign("asset/\(number)") == number)
        }
        try index.flush()
        let stamp = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        try index.flush()
        let again = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        #expect(stamp == again)
        let reloaded = try IDIndex(url: url)
        #expect(try reloaded.resolve("50") == "asset/50")
        #expect(try reloaded.assign("asset/51") == 51)
    }

    /// A half-written index used to reach the caller as "The data couldn't be
    /// read because it isn't in the correct format", naming nothing.
    @Test func aTruncatedIndexNamesTheFileAndTheRepair() throws {
        let url = Self.scratchURL()
        let whole = try JSONEncoder().encode(Self.populatedRecord())
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try whole.prefix(whole.count / 2).write(to: url)
        do {
            _ = try IDIndex(url: url)
            Issue.record("expected the damaged index to be refused")
        } catch let error as PhotoCTLError {
            #expect(error.code == "capability_host_unhealthy")
            #expect(error.message.contains(url.path))
            #expect(error.message.contains("not valid id-index JSON"))
            #expect(error.message.contains("rebuild"))
        }
    }

    /// `nextId` at `Int.max` overflowed on the next assignment, which traps
    /// and kills the signed host; launchd then restarted it into the same
    /// crash. Loading the file has to refuse it instead.
    @Test func aHostileNextIdIsRefusedInsteadOfCrashingTheHost() throws {
        let url = Self.scratchURL()
        var record = Self.populatedRecord()
        record.nextId = Int.max
        try Self.write(record, to: url)
        do {
            _ = try IDIndex(url: url)
            Issue.record("expected the crafted nextId to be refused")
        } catch let error as PhotoCTLError {
            #expect(error.code == "capability_host_unhealthy")
            #expect(error.message.contains("nextId \(Int.max)"))
            #expect(error.message.contains(url.path))
        }
    }

    /// Clamping a nonsense `nextId` up to 1 quietly handed id 1 to a second
    /// photo. Damage is damage, in both directions.
    @Test func aNextIdBelowOneIsRefusedRatherThanClamped() throws {
        let url = Self.scratchURL()
        var record = Self.populatedRecord()
        record.nextId = 0
        try Self.write(record, to: url)
        #expect(throws: PhotoCTLError.self) {
            _ = try IDIndex(url: url)
        }
    }

    @Test func aFileThatIsNotAnIndexIsRefused() throws {
        let url = Self.scratchURL()
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("{}".utf8).write(to: url)
        do {
            _ = try IDIndex(url: url)
            Issue.record("expected an index with no nextId to be refused")
        } catch let error as PhotoCTLError {
            #expect(error.message.contains("key nextId is missing"))
        }
    }

    /// The same guard one level down, so no in-memory record can trap either.
    @Test func assignThrowsInsteadOfOverflowing() throws {
        var record = IDIndexRecord.empty
        record.nextId = Int.max
        #expect(!record.nextIdIsInRange)
        #expect(throws: PhotoCTLError.self) {
            _ = try record.assign("asset/new")
        }
        // A localIdentifier the record already knows still answers: reading
        // stored ids never needs a new one.
        record.byLocalIdentifier["asset/known"] = 7
        #expect(try record.assign("asset/known") == 7)
    }

    @Test func aRepairedIndexLoadsAgain() throws {
        let url = Self.scratchURL()
        var record = Self.populatedRecord()
        record.nextId = Int.max
        try Self.write(record, to: url)
        #expect(throws: PhotoCTLError.self) { _ = try IDIndex(url: url) }
        try Self.write(Self.populatedRecord(), to: url)
        let index = try IDIndex(url: url)
        #expect(try index.resolve("1") == "asset/a")
        #expect(try index.assign("asset/c") == 3)
    }

    private static func scratchURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("photoctl-id-\(UUID().uuidString)")
            .appendingPathComponent("id-index.json")
    }

    private static func populatedRecord() -> IDIndexRecord {
        IDIndexRecord(
            nextId: 3,
            byLocalIdentifier: ["asset/a": 1, "asset/b": 2],
            byNumericId: ["1": "asset/a", "2": "asset/b"],
            cloudToLocal: [:],
            generation: 1
        )
    }

    private static func write(_ record: IDIndexRecord, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try JSONEncoder().encode(record).write(to: url)
    }

    @Test func errorResponsesAlsoPersistAssignedIDs() throws {
        let url = Self.scratchURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let index = try IDIndex(url: url)
        #expect(throws: PhotoCTLError.self) {
            try index.persisting {
                _ = try index.assign("asset/error-candidate")
                throw PhotoCTLError.notFound("fixture")
            }
        }
        #expect(try IDIndex(url: url).resolve("1") == "asset/error-candidate")
    }

    @Test func unflushedIdsAreNeverHandedOutTwice() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("photoctl-id-\(UUID().uuidString)")
            .appendingPathComponent("id-index.json")
        let index = try IDIndex(url: url)
        _ = try index.assign("asset/a")
        _ = try index.assign("asset/b")
        try index.flush()
        let reloaded = try IDIndex(url: url)
        #expect(reloaded.snapshot().byNumericId["1"] == "asset/a")
        #expect(reloaded.snapshot().byNumericId["2"] == "asset/b")
        #expect(try reloaded.assign("asset/c") == 3)
    }
}
