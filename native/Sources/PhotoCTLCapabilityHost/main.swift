import AppKit
import Foundation
import PhotoCTLCore

HostIO.ignoreBrokenPipe()

_ = NSApplication.shared
NSApp.setActivationPolicy(.accessory)

var socketOverride: String?
var index = 1
let arguments = CommandLine.arguments
while index < arguments.count {
    let item = arguments[index]
    if item == "--socket", index + 1 < arguments.count {
        socketOverride = arguments[index + 1]
        index += 2
        continue
    }
    if item == "--run-capability-host" {
        index += 1
        continue
    }
    index += 1
}

guard let server = HostRuntime.start(socketOverride: socketOverride) else { exit(1) }
// Run the full AppKit event loop, not a bare run loop. macOS registers this
// process as an app; one that never finishes launching cannot answer Finder,
// which then says it "is not open anymore" when someone opens it.
withExtendedLifetime(server) {
    NSApp.run()
}
