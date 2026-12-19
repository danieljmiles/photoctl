import Foundation
import Testing
import PhotoCTLCore
import PhotoCTLKit

/// Finding 2 of the deep test report: `search`, `--subtype`, `--in-cloud`
/// and `--local` read only the newest `AssetQuery.maxScan` assets of a
/// 46,030-asset library and said nothing about it, so an answer cut at the
/// cap looked exactly like a complete one. The cap stays. The silence does
/// not.
struct ScanReportTests {
    /// A library with one asset worth finding. `needle` is the only
    /// panorama and the only `IMG_1069.JPG`; where it sits decides whether
    /// a capped walk can reach it.
    private func library(count: Int, needle: Int?) -> FakePhotoLibrary {
        let newest = Date(timeIntervalSince1970: 1_700_000_000)
        var assets: [AssetSnapshot] = []
        for index in 0..<count {
            let created = newest.addingTimeInterval(-Double(index) * 60)
            let isNeedle = index == needle
            assets.append(
                AssetSnapshot(
                    row: AssetRow(
                        id: index + 1,
                        localIdentifier: "asset/\(index)",
                        mediaType: "photo",
                        mediaSubtypes: isNeedle ? ["panorama"] : [],
                        pixelWidth: 100,
                        pixelHeight: 100,
                        creationDate: DateParser.isoString(created),
                        favorite: false,
                        originalFilename: isNeedle ? "IMG_1069.JPG" : "OTHER_\(index).JPG"
                    ),
                    creationDate: created,
                    modificationDate: created
                )
            )
        }
        return FakePhotoLibrary(assets: assets)
    }

    @Test func aSubtypeWalkThatStopsAtTheCapSaysSo() throws {
        let library = library(count: AssetQuery.maxScan + 1, needle: AssetQuery.maxScan)
        var query = SearchQuery()
        query.asset.subtype = .panorama
        query.asset.limit = 500

        let result = try library.list(query)

        #expect(result.rows.isEmpty)
        #expect(result.scan.truncated)
        #expect(result.scan.scanned == AssetQuery.maxScan)
        #expect(result.scan.scanLimit == AssetQuery.maxScan)
        #expect(result.scan.candidates == AssetQuery.maxScan + 1)
        #expect(result.scan.returned == 0)
    }

    @Test func aFilenameSearchThatStopsAtTheCapSaysSo() throws {
        let library = library(count: AssetQuery.maxScan + 1, needle: AssetQuery.maxScan)
        var query = SearchQuery()
        query.text = "IMG_1069.JPG"
        query.asset.limit = 10

        let result = try library.list(query)

        #expect(result.rows.isEmpty)
        #expect(result.scan.truncated)
        #expect(result.scan.scanned == AssetQuery.maxScan)
    }

    @Test func aWalkThatReadEverythingSaysNothing() throws {
        let library = library(count: 10, needle: 3)
        var query = SearchQuery()
        query.asset.subtype = .panorama
        query.asset.limit = 500

        let result = try library.list(query)

        #expect(result.rows.count == 1)
        #expect(!result.scan.truncated)
        #expect(result.scan.humanNotice.isEmpty)
        #expect(result.scan.jsonDictionary().isEmpty)
    }

    @Test func aFullPageIsNotACutAnswer() throws {
        // `--local` matches every asset here, so the walk stops because the
        // page the caller asked for is full, not because the cap ran out.
        let library = library(count: AssetQuery.maxScan + 1, needle: nil)
        var query = SearchQuery()
        query.asset.availability = .local
        query.asset.limit = 25

        let result = try library.list(query)

        #expect(result.rows.count == 25)
        #expect(!result.scan.truncated)
    }

    /// Without a cursor, images Vision could not read were counted and then
    /// dropped, so the answer looked like a clean miss.
    @Test func anOffsetVisionSearchSaysWhichImagesItCouldNotRead() throws {
        let library = library(count: 3, needle: nil)
        library.visionText = ["asset/0": "receipt"]
        var query = SearchQuery()
        query.textInImage = "invoice"

        let result = try library.list(query)

        #expect(result.rows.isEmpty)
        #expect(!result.scan.truncated)
        #expect(result.scan.humanNotice.contains("2 image(s) are not on this Mac"))
        #expect(result.scan.unreadable == 2)
        let object = result.scan.jsonDictionary()
        #expect(object["code"] as? String == ScanReport.unreadableCode)
        #expect(object["unreadable"] as? Int == 2)
    }

    @Test func theNoticeNamesTheNumbersInBothModes() throws {
        let report = ScanReport(
            truncated: true,
            scanned: 2000,
            scanLimit: 2000,
            candidates: 47914,
            returned: 5
        )

        let line = report.humanNotice
        #expect(line.contains("incomplete"))
        #expect(line.contains("2,000"))
        // The prose and the object must not use one word for two numbers:
        // `candidates` is the population, `returned` is the match count.
        #expect(line.contains("5 rows returned"))
        #expect(line.contains("47,914"))
        #expect(!line.contains("\n"))

        let object = report.jsonDictionary()
        #expect(object["status"] as? String == "partial")
        #expect(object["code"] as? String == ScanReport.code)
        #expect(object["truncated"] as? Bool == true)
        #expect(object["scanned"] as? Int == 2000)
        #expect(object["scanLimit"] as? Int == 2000)
        #expect(object["candidates"] as? Int == 47914)
        #expect(object["returned"] as? Int == 5)

        // One object on one line, the shape stderr already carries.
        let encoded = try JSONSupport.encodeObject(object, pretty: false)
        #expect(!encoded.contains("\n"))
        #expect(encoded.contains("\"code\":\"scan_truncated\""))
    }

    @Test func theHostedOutputCarriesTheReportBesideTheArray() throws {
        let library = library(count: AssetQuery.maxScan + 1, needle: AssetQuery.maxScan)

        let output = try HostedRunner.output(
            argv: ["recent", "--subtype", "panorama", "--limit", "500"],
            library: library
        )

        // stdout keeps the documented bare asset array.
        let rows = try JSONDecoder().decode([AssetRow].self, from: output.payload)
        #expect(rows.isEmpty)
        #expect(output.scan?.truncated == true)
        #expect(output.scan?.candidates == AssetQuery.maxScan + 1)
    }

    @Test func aCommandThatNeverWalksCarriesNoReport() throws {
        let output = try HostedRunner.output(argv: ["stats"], library: FakeFixtures.holidayLibrary())
        #expect(output.scan == nil)
    }
}
