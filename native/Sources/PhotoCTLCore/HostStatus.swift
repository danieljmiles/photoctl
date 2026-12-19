import Foundation

public enum HostStatusFactory {
    public static func ready(photos: AuthorizationSnapshot, appPath: String, socketPath: String) -> [String: Any] {
        [
            "status": "ok",
            "installed": true,
            "available": true,
            "ready": true,
            "fullReady": photos.canRead,
            "protocolVersion": PhotoCTLInfo.protocolVersion,
            "expectedProtocolVersion": PhotoCTLInfo.protocolVersion,
            "scope": PhotoCTLInfo.scope,
            "supportsStdin": false,
            "supportsTTYStdin": false,
            "supportsWorkingDirectory": false,
            "socket": ["path": socketPath, "secure": true],
            "app": [
                "path": appPath,
                "installed": true,
                "bundleIdentifier": PhotoCTLInfo.bundleIdentifier,
            ],
            "permissions": ["photos": photos.status.rawValue],
            "commandScope": CapabilityPolicy.commandScopePayload(),
            "error": NSNull(),
        ]
    }
}
