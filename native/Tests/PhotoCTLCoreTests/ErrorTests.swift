import Foundation
import Testing
import PhotoCTLCore

struct ErrorTests {
    @Test func stderrContractKeys() throws {
        let error = PhotoCTLError.notFound("Unknown numeric id 9.")
        let object = error.jsonObject()
        #expect(object["status"] == "error")
        #expect(object["code"] == "not_found")
        #expect(object["message"] == "Unknown numeric id 9.")
        let data = try JSONCoding.encodeError(error)
        let text = String(data: data, encoding: .utf8) ?? ""
        #expect(text.contains("\"status\":\"error\""))
    }

    @Test func requiredCodesExist() {
        let codes = [
            PhotoCTLError.unknownCommand("x").code,
            PhotoCTLError.missingArgument("id").code,
            PhotoCTLError.invalidArgument("limit", "x").code,
            PhotoCTLError.notFound("x").code,
            PhotoCTLError.ambiguousAlbum(query: "Holiday", candidates: []).code,
            PhotoCTLError.authorizationDenied("denied").code,
            PhotoCTLError.authorizationRestricted.code,
            PhotoCTLError.authorizationNotDetermined.code,
            PhotoCTLError.hostUnavailable("down").code,
            PhotoCTLError.hostUnhealthy("bad").code,
            PhotoCTLError.hostTimeout("stalled").code,
            PhotoCTLError.protocolMismatch.code,
            PhotoCTLError.refusedWrite.code,
            PhotoCTLError.previewUnavailable("none").code,
            PhotoCTLError.deadlineExceeded("late").code,
        ]
        #expect(Set(codes) == [
            "unknown_command", "missing_argument", "invalid_argument", "not_found",
            "ambiguous_album", "authorization_denied", "authorization_restricted",
            "authorization_not_determined",             "capability_host_unavailable",
            "capability_host_unhealthy", "capability_host_timeout",
            "protocol_mismatch", "read_only",
            "preview_unavailable", "deadline_exceeded",
        ])
    }

    @Test func usageErrorsExitTwo() {
        #expect(PhotoCTLError.unknownCommand("x").exitCode == 2)
        #expect(PhotoCTLError.missingArgument("id").exitCode == 2)
        #expect(PhotoCTLError.notFound("x").exitCode == 1)
        #expect(PhotoCTLError.refusedWrite.exitCode == 1)
    }

    @Test func versionIdentifiesHostBundle() {
        #expect(PhotoCTLInfo.bundleIdentifier == "net.macstories.photoctl.capability-host")
        #expect(PhotoCTLInfo.protocolVersion == 2)
    }
}
