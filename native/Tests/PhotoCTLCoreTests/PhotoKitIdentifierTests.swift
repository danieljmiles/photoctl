import Darwin
import Foundation
import Testing
import PhotoCTLCore
import PhotoCTLKit
import PhotoCTLObjC

struct PhotoKitIdentifierTests {
    @Test func localIdentifierFormatIsRecognized() {
        #expect(PhotoKitIdentifiers.looksLikeLocalIdentifier("00000000-0000-0000-0000-000000000000/L0/001"))
        #expect(PhotoKitIdentifiers.looksLikeLocalIdentifier("A1B2C3D4-E5F6-7890-ABCD-EF1234567890/L0/040"))
        #expect(!PhotoKitIdentifiers.looksLikeLocalIdentifier("42"))
        #expect(!PhotoKitIdentifiers.looksLikeLocalIdentifier("cloud-token-xyz"))
        #expect(!PhotoKitIdentifiers.looksLikeLocalIdentifier("not-a-uuid/L0/001"))
    }

    @Test func cloudMappingSkipsLocalIdentifierFormat() {
        #expect(!PhotoKitIdentifiers.looksLikeCloudToken("00000000-0000-0000-0000-000000000000/L0/001"))
        #expect(!PhotoKitIdentifiers.looksLikeCloudToken("9"))
        #expect(PhotoKitIdentifiers.looksLikeCloudToken("AAECAwQFBgcICQoLDA0ODxAREhM"))
        #expect(CloudIdentifiers.localIdentifier(forCloud: "00000000-0000-0000-0000-000000000000/L0/001") == nil)
        #expect(CloudIdentifiers.string(for: "not-a-local-id") == nil)
        #expect(CloudIdentifiers.strings(for: ["42", "not-a-local-id"]).isEmpty)
    }

    @Test func acceptedLocalIdentifierRequiresExactEquality() {
        let assetA = "00000000-0000-0000-0000-000000000001/L0/001"
        let assetB = "00000000-0000-0000-0000-000000000079/L0/001"
        let aUuidBTail = "00000000-0000-0000-0000-000000000001/L0/079"
        let foreignUuidATail = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa/L0/001"
        #expect(PhotoKitIdentifiers.acceptedLocalIdentifier(requested: assetA, fetched: assetA) == assetA)
        #expect(PhotoKitIdentifiers.acceptedLocalIdentifier(requested: assetA, fetched: assetB) == nil)
        #expect(PhotoKitIdentifiers.acceptedLocalIdentifier(requested: assetA, fetched: aUuidBTail) == nil)
        #expect(PhotoKitIdentifiers.acceptedLocalIdentifier(requested: assetA, fetched: foreignUuidATail) == nil)
        #expect(PhotoKitIdentifiers.acceptedLocalIdentifier(requested: foreignUuidATail, fetched: assetA) == nil)
        #expect(PhotoKitIdentifiers.acceptedLocalIdentifier(requested: assetA, fetched: nil) == nil)
        #expect(PhotoKitIdentifiers.acceptedLocalIdentifier(requested: "not-a-local-id", fetched: assetA) == nil)
    }

    @Test func catchingShimReturnsNilOnException() {
        #expect(PhotoCTLRaiseThenCatchForTests() == nil)
        #expect(PhotoCTLPerformCatching { nil } == nil)
        #expect(PhotoCTLPerformCatching { "ok" as NSString } as? String == "ok")
    }

    @Test func writeToClosedSocketDoesNotTerminate() throws {
        HostIO.ignoreBrokenPipe()
        var pair = [Int32](repeating: -1, count: 2)
        #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        HostIO.applyNoSIGPIPE(pair[0])
        close(pair[1])
        do {
            try HostIO.writeAll(pair[0], Data("photoctl-sigpipe-test".utf8))
            Issue.record("expected write to a closed socket to fail")
        } catch let error as PhotoCTLError {
            #expect(error.code == "invalid_frame")
        }
        close(pair[0])
    }
}
