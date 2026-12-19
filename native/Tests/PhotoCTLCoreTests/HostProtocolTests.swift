import Testing
import PhotoCTLCore

struct HostProtocolTests {
    @Test func runValidatesHostedArgv() throws {
        let request = HostRequest.run(["recent", "--limit", "5", "--json"])
        try request.validate()
    }

    @Test func runRefusesWrites() {
        let request = HostRequest.run(["delete", "1"])
        do {
            try request.validate()
            Issue.record("expected read_only")
        } catch let error as PhotoCTLError {
            #expect(error.code == "read_only")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func pingRejectsExtraFields() {
        let request = HostRequest(operation: "ping", argv: ["recent"])
        do {
            try request.validate()
            Issue.record("expected invalid_argument")
        } catch let error as PhotoCTLError {
            #expect(error.code == "invalid_argument")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }
}
