import Darwin
import Foundation

/// Socket helpers for the Capability Host. SIGPIPE must never terminate
/// the shared host when a client disconnects mid-write.
public enum HostIO {
    public static let listenBacklog: Int32 = 64

    /// How long the host waits on one client for a request to arrive, or
    /// for room to write the reply. Clients send the moment they connect
    /// and read until the reply ends, so only a stuck client comes near it.
    public static let clientTimeout: TimeInterval = 10

    public static func ignoreBrokenPipe() {
        signal(SIGPIPE, SIG_IGN)
    }

    @discardableResult
    public static func applyNoSIGPIPE(_ fd: Int32) -> Bool {
        var on: Int32 = 1
        return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on))) == 0
    }

    /// Bounds every blocking read and write on `fd` to `seconds`. A zero
    /// timeval means "wait forever" to the kernel, so this never sets one.
    @discardableResult
    public static func applyTimeout(_ fd: Int32, seconds: TimeInterval) -> Bool {
        let bounded = max(0.001, seconds)
        let whole = bounded.rounded(.down)
        var value = timeval(
            tv_sec: __darwin_time_t(whole),
            tv_usec: __darwin_suseconds_t((bounded - whole) * 1_000_000)
        )
        let size = socklen_t(MemoryLayout<timeval>.size)
        let reading = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &value, size) == 0
        let writing = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &value, size) == 0
        return reading && writing
    }

    public static func writeAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var sent = 0
            let bytes = raw.bindMemory(to: UInt8.self)
            while sent < bytes.count {
                let wrote = Darwin.write(fd, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
                if wrote <= 0 { throw PhotoCTLError.invalidFrame }
                sent += wrote
            }
        }
    }
}
