import Testing
import PhotoCTLCore

struct PolicyTests {
    /// The read-only promise: a write verb never parses into a command.
    @Test func everyWriteCommandIsRefused() {
        for verb in CapabilityPolicy.writeCommands {
            do {
                _ = try HostedInvocation.parse([verb, "1"])
                Issue.record("expected read_only for \(verb)")
            } catch let error as PhotoCTLError {
                #expect(error.code == "read_only")
            } catch {
                Issue.record("unexpected error for \(verb): \(error)")
            }
        }
    }
}
