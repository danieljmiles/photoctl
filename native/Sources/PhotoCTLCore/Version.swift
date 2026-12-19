/// Facts the host and the Python client must agree on. The client states
/// the same values in `photoctl/__init__.py`; tests/test_release_surface.py
/// keeps the two equal.
public enum PhotoCTLInfo {
    public static let protocolVersion = 2
    public static let scope = "photos-read"
    public static let bundleIdentifier = "net.macstories.photoctl.capability-host"
}
