import AppKit
import CoreServices
import Foundation
import PhotoCTLCore

/// The items selected in the Photos app, read with Apple Events.
///
/// PhotoKit has no notion of a selection; only the app does. Reading it
/// needs the Automation grant (PhotoCTL Capability Host → Photos), a
/// separate permission from Photos library access. A normal read never
/// asks for it: `permission(ask: false)` only looks, and
/// `photoctl permissions automation` is the one command that asks.
public enum PhotosSelection {
    public static let bundleIdentifier = "com.apple.Photos"

    public enum Permission: String, Sendable {
        case granted
        case notDetermined
        case denied
        case photosNotRunning
        case unknown
    }

    private struct ScriptOutcome: Sendable {
        var identifiers: [String]
        var errorNumber: Int?
        var errorMessage: String?
    }

    public static func isRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    /// The Automation grant for Photos. With `ask`, macOS may show its
    /// prompt and this waits for the answer, so it must not run on the main
    /// thread. Photos has to be open either way.
    public static func permission(ask: Bool) -> Permission {
        guard isRunning() else { return .photosNotRunning }
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleIdentifier)
        guard let address = target.aeDesc else { return .unknown }
        let status = AEDeterminePermissionToAutomateTarget(
            address,
            AEEventClass(typeWildCard),
            AEEventID(typeWildCard),
            ask
        )
        switch Int(status) {
        case Int(noErr): return .granted
        case Int(errAEEventWouldRequireUserConsent): return .notDetermined
        case Int(errAEEventNotPermitted): return .denied
        case Int(procNotFound): return .photosNotRunning
        default: return .unknown
        }
    }

    /// The Photos identifiers of the selected items, in the order Photos
    /// lists them.
    public static func identifiers() throws -> [String] {
        switch permission(ask: false) {
        case .granted:
            break
        case .unknown:
            throw PhotoCTLError.selectionUnavailable("Could not verify Automation access. Run photoctl permissions automation before reading the selection.")
        case .notDetermined:
            throw PhotoCTLError.automationNotDetermined
        case .denied:
            throw PhotoCTLError.automationDenied
        case .photosNotRunning:
            throw PhotoCTLError.photosNotRunning
        }
        // A hung Photos must not hold the single-flight host past the
        // caller's deadline.
        let seconds = Int(max(5, min(60, (HostDeadline.remaining() ?? 30) - 2)))
        let source = """
        with timeout of \(seconds) seconds
            tell application id "\(bundleIdentifier)"
                set found to {}
                repeat with selectedItem in (get selection)
                    set end of found to (id of selectedItem)
                end repeat
                return found
            end tell
        end timeout
        """
        // NSAppleScript is not thread-safe; the host's main thread runs its
        // run loop, so the script goes there, and only plain values return.
        let outcome: ScriptOutcome = DispatchQueue.main.sync {
            var errorInfo: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&errorInfo)
            if let errorInfo {
                return ScriptOutcome(
                    identifiers: [],
                    errorNumber: errorInfo[NSAppleScript.errorNumber] as? Int ?? 0,
                    errorMessage: errorInfo[NSAppleScript.errorMessage] as? String
                )
            }
            guard let result, result.numberOfItems > 0 else {
                return ScriptOutcome(identifiers: [], errorNumber: nil, errorMessage: nil)
            }
            let identifiers = (1...result.numberOfItems).compactMap { result.atIndex($0)?.stringValue }
            return ScriptOutcome(identifiers: identifiers, errorNumber: nil, errorMessage: nil)
        }
        guard let number = outcome.errorNumber else { return outcome.identifiers }
        switch number {
        case Int(errAEEventNotPermitted): throw PhotoCTLError.automationDenied
        case Int(errAEEventWouldRequireUserConsent): throw PhotoCTLError.automationNotDetermined
        case Int(procNotFound): throw PhotoCTLError.photosNotRunning
        default:
            let message = outcome.errorMessage ?? "error \(number)"
            throw PhotoCTLError.selectionUnavailable("Photos did not report its selection: \(message).")
        }
    }
}
