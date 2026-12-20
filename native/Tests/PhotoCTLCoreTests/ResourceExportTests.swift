import Foundation
import ObjectiveC
import Photos
import Testing
import PhotoCTLCore
@testable import PhotoCTLKit

struct ResourceExportTests {
    /// Photos finished without an error and without a byte for a Live Photo
    /// video that exists. Reported as `resource_unavailable`, `--resource all`
    /// called it skipped and exited 0.
    @Test func aFileWithNoDataIsAFailedExport() throws {
        let selector = #selector(
            PHAssetResourceManager.requestData(for:options:dataReceivedHandler:completionHandler:)
        )
        let method = try #require(class_getInstanceMethod(PHAssetResourceManager.self, selector))
        // Stands in for Photos: completes at once, with no data and no error.
        let empty: @convention(block) (
            AnyObject, AnyObject, AnyObject?, AnyObject, @escaping @convention(block) (NSError?) -> Void
        ) -> Int32 = { _, _, _, _, completion in
            completion(nil)
            return 1
        }
        let original = method_setImplementation(method, imp_implementationWithBlock(empty))
        defer { method_setImplementation(method, original) }
        let resource = try #require(class_createInstance(PHAssetResource.self, 0) as? PHAssetResource)
        #expect {
            try ResourceExport.write(resource, allowNetwork: false, to: nil, cancelled: { false })
        } throws: { ($0 as? PhotoCTLError)?.code == "export_failed" }
    }
}
