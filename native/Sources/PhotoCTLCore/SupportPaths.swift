import Foundation

public enum SupportPaths {
    public static let applicationSupportName = "PhotoCTL"
    public static let idIndexFileName = "id-index.json"
    public static let idIndexGenerationFileName = "id-index.generation"

    public static func directory(override: String? = ProcessInfo.processInfo.environment["PHOTOCTL_SUPPORT_DIR"]) -> URL {
        if let override, !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/\(applicationSupportName)", isDirectory: true)
    }

    public static func idIndexURL(override: String? = ProcessInfo.processInfo.environment["PHOTOCTL_SUPPORT_DIR"]) -> URL {
        directory(override: override).appendingPathComponent(idIndexFileName)
    }
}
