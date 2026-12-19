import Testing
import PhotoCTLCore

struct SearchTextTests {
    @Test func foldsNarrowNoBreakSpaceToRegularSpace() {
        let nnbsp = "\u{202F}"
        #expect(SearchText.normalize("10:30\(nnbsp)AM") == "10:30 am")
        #expect(SearchText.normalize("10:30 AM") == "10:30 am")
        #expect(SearchText.contains("Screen Recording 2026-09-17 at 10:30\(nnbsp)AM.mov", query: "10:30 AM"))
        #expect(!SearchText.contains("Screen Recording 2026-09-17 at 10:30\(nnbsp)AM.mov", query: "10:31 AM"))
    }
}
