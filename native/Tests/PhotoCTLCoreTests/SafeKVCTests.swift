import Foundation
import Testing
import PhotoCTLObjC

private final class ScalarFixture: NSObject {
    @objc var negativeSize: Int32 { -1 }
}

struct SafeKVCTests {
    @Test func signedScalarKeepsItsSign() {
        let value = PhotoCTLSafeValueForKey(ScalarFixture(), "negativeSize") as? NSNumber
        #expect(value?.intValue == -1)
    }

    @Test func undefinedKeyDoesNotRaise() {
        let object = NSObject()
        #expect(PhotoCTLSafeValueForKey(object, "isLocallyAvailable") == nil)
        #expect(PhotoCTLSafeValueForKeyPath(object, "location.coordinate.latitude") == nil)
    }

    @Test func definedKeyStillReads() {
        let object = NSMutableDictionary()
        object["isLocallyAvailable"] = true
        object["pixelWidth"] = 640
        #expect(PhotoCTLSafeValueForKey(object, "isLocallyAvailable") as? Bool == true)
        #expect((PhotoCTLSafeValueForKey(object, "pixelWidth") as? NSNumber)?.intValue == 640)
    }
}
