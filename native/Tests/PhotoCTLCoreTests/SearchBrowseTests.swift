import Foundation
import Testing
import PhotoCTLCore
import PhotoCTLKit

/// `search` end to end, over a library shaped the way a live browse sees one.
///
/// The assets here carry no `albumTitles`, because `LivePhotoLibrary` fills
/// none: a snapshot cannot carry them without one collection fetch per asset.
/// `FakeFixtures.holidayLibrary` fills them by hand, which is why the existing
/// unit tests passed while `photoctl search Wallpapers` returned nothing.
struct SearchBrowseTests {
    private func library() -> FakePhotoLibrary {
        let wallpapers = AlbumRow(
            id: 4013,
            localIdentifier: "album/wallpapers",
            title: "Wallpapers",
            type: "user",
            subtype: "regular",
            assetCount: 1
        )
        // Its UUID contains "769" — the substring accident that made
        // `search 769` return other people's photos.
        let inAlbum = snapshot(
            id: 4093,
            localIdentifier: "7692A1C4-BA66-4C08-8E62-1BBD32776041/L0/001",
            filename: "wallpaper-blue.png",
            albums: ["album/wallpapers"],
            secondsAgo: 0
        )
        let named = snapshot(
            id: 769,
            localIdentifier: "0A1B2C3D-1111-4222-8333-444455556666/L0/001",
            filename: "IMG_1234.JPG",
            secondsAgo: 100
        )
        let byFilename = snapshot(
            id: 313,
            localIdentifier: "C41D9F0E-BA66-4C08-8E62-1BBD32776041/L0/001",
            filename: "IMG_0769.JPG",
            secondsAgo: 200
        )
        return FakePhotoLibrary(albums: [wallpapers], assets: [inAlbum, named, byFilename])
    }

    private func snapshot(
        id: Int,
        localIdentifier: String,
        filename: String,
        albums: [String] = [],
        secondsAgo: TimeInterval
    ) -> AssetSnapshot {
        let created = Date(timeIntervalSince1970: 1_700_000_000 - secondsAgo)
        return AssetSnapshot(
            row: AssetRow(
                id: id,
                localIdentifier: localIdentifier,
                cloudIdentifier: "\(localIdentifier.prefix(36)):001:ExampleCloudIdentifier0000000",
                mediaType: "photo",
                pixelWidth: 4032,
                pixelHeight: 3024,
                creationDate: DateParser.isoString(created),
                modificationDate: DateParser.isoString(created),
                favorite: false,
                originalFilename: filename
            ),
            albumLocalIdentifiers: albums,
            resourceFilenames: [filename],
            creationDate: created,
            modificationDate: created
        )
    }

    private func search(_ text: String, in library: FakePhotoLibrary) throws -> [Int] {
        let data = try HostedRunner.run(argv: ["search", text], library: library)
        return try JSONDecoder().decode([AssetRow].self, from: data).map(\.id)
    }

    @Test func albumTitleReturnsTheAlbumsAssets() throws {
        // Finding 1: the album pass fetched the right photos and the text
        // filter threw them away again.
        #expect(try search("Wallpapers", in: library()) == [4093])
    }

    @Test func numericIDResolvesInsteadOfScanning() throws {
        // Finding 3: `search 769` returned assets whose identifiers merely
        // contained "769", and not the asset that is 769.
        let ids = try search("769", in: library())
        #expect(ids.contains(769))
        #expect(!ids.contains(4093))
        // A filename that really contains the digits still matches.
        #expect(ids.contains(313))
    }

    @Test func localIdentifierResolvesToOneAsset() throws {
        let ids = try search("0A1B2C3D-1111-4222-8333-444455556666/L0/001", in: library())
        #expect(ids == [769])
    }

    @Test func partOfAnIdentifierMatchesNothing() throws {
        #expect(try search("0A1B2C3D", in: library()).isEmpty)
        #expect(try search("ExampleCl", in: library()).isEmpty)
    }

    @Test func filenameSearchStillWorks() throws {
        #expect(try search("IMG_1234", in: library()) == [769])
        #expect(try search("wallpaper-blue", in: library()) == [4093])
    }

    // MARK: - Several matching albums, and pages

    /// Two albums called "WhatsApp", the way one real library has three: the
    /// one listed first holds photos from 2017, the other holds last month's.
    /// One filename also matches, and it is newer than either album.
    private func whatsAppLibrary() -> FakePhotoLibrary {
        let older = AlbumRow(
            id: 4014, localIdentifier: "album/wa-old", title: "WhatsApp", type: "user", subtype: "regular", assetCount: 3
        )
        let newer = AlbumRow(
            id: 4021, localIdentifier: "album/wa-new", title: "WhatsApp", type: "user", subtype: "regular", assetCount: 3
        )
        var assets: [AssetSnapshot] = []
        for n in 0..<3 {
            assets.append(snapshot(
                id: 100 + n, localIdentifier: "OLD-\(n)/L0/001", filename: "old-\(n).jpg",
                albums: ["album/wa-old"], secondsAgo: 200_000_000 + Double(n)
            ))
            assets.append(snapshot(
                id: 200 + n, localIdentifier: "NEW-\(n)/L0/001", filename: "new-\(n).jpg",
                albums: ["album/wa-new"], secondsAgo: 1_000 + Double(n)
            ))
        }
        assets.append(snapshot(
            id: 300, localIdentifier: "FILE-0/L0/001", filename: "WhatsApp Image 2026-09-21.jpeg", secondsAgo: 10
        ))
        return FakePhotoLibrary(albums: [older, newer], assets: assets)
    }

    private func ids(_ argv: [String], in library: FakePhotoLibrary) throws -> [Int] {
        let data = try HostedRunner.run(argv: argv, library: library)
        return try JSONDecoder().decode([AssetRow].self, from: data).map(\.id)
    }

    @Test func sameTitledAlbumsGiveTheirNewestAssetsFirst() throws {
        // The album listed first filled the page on its own, so the answer
        // was its 2017 photos and last month's never appeared.
        #expect(try ids(["search", "WhatsApp", "--limit", "3"], in: whatsAppLibrary()) == [200, 201, 202])
    }

    @Test func albumMatchesComeBeforeFilenameMatches() throws {
        #expect(
            try ids(["search", "WhatsApp", "--limit", "10"], in: whatsAppLibrary())
                == [200, 201, 202, 100, 101, 102, 300]
        )
    }

    @Test func pagesNeitherRepeatNorSkipRows() throws {
        // Re-sorting every group together let the filename match jump ahead
        // on a later page, so pages repeated some rows and dropped others.
        let library = whatsAppLibrary()
        let whole = try ids(["search", "WhatsApp", "--limit", "10"], in: library)
        for size in 1...4 {
            var paged: [Int] = []
            var offset = 0
            while offset < whole.count {
                paged += try ids(
                    ["search", "WhatsApp", "--limit", String(size), "--offset", String(offset)],
                    in: library
                )
                offset += size
            }
            #expect(paged == whole, "pages of \(size)")
        }
    }

    @Test func theAssetATextNamesComesFirstEvenWhenOlder() throws {
        let named = snapshot(id: 42, localIdentifier: "NAMED/L0/001", filename: "IMG_0001.JPG", secondsAgo: 5_000)
        let byFilename = snapshot(id: 7, localIdentifier: "FILE/L0/001", filename: "IMG_0042.JPG", secondsAgo: 10)
        let library = FakePhotoLibrary(assets: [byFilename, named])
        #expect(try ids(["search", "42"], in: library) == [42, 7])
    }

    @Test func anAlbumStopsAtTheFirstAssetTooOldForThePage() throws {
        let big = AlbumRow(id: 1, localIdentifier: "album/big", title: "Big", type: "user", subtype: "regular", assetCount: 1_000)
        let assets = (0..<1_000).map { n in
            snapshot(
                id: 1_000 + n, localIdentifier: "BIG-\(n)/L0/001", filename: "big-\(n).jpg",
                albums: ["album/big"], secondsAgo: Double(n)
            )
        }
        let library = FakePhotoLibrary(albums: [big], assets: assets)
        var query = SearchQuery()
        query.text = "Big"
        query.asset.limit = 5

        let result = try library.list(query)

        #expect(result.rows.map(\.id) == [1_000, 1_001, 1_002, 1_003, 1_004])
        #expect(result.scan.scanned == 5)
        #expect(!result.scan.truncated)
    }

    @Test func mergedAlbumsFillAPageWithoutReadingEveryAlbum() throws {
        // Five albums of one title, each newer than the one before. Read in
        // turn, the pass spent the whole budget before it reached the newest
        // album. Merged newest first, 500 reads fill a page of 500.
        let library = sameTitleLibrary()
        var query = SearchQuery()
        query.text = "Same"
        query.asset.limit = 500

        let result = try library.list(query)

        #expect(!result.scan.truncated)
        #expect(result.scan.scanned == 500)
        #expect(result.rows.map(\.id) == Array(12_000..<12_500))
    }

    @Test func runningOutOfBudgetInTheAlbumPassSaysSo() throws {
        // A filter nothing in the albums passes makes the pass read every
        // asset it can reach, so the budget runs out there.
        let library = sameTitleLibrary()
        var query = SearchQuery()
        query.text = "Same"
        query.asset.limit = 500
        query.asset.subtype = .panorama

        let result = try library.list(query)

        #expect(result.scan.truncated)
        #expect(result.scan.scanned == AssetQuery.maxScan)
        #expect(result.rows.isEmpty)
    }

    private func sameTitleLibrary() -> FakePhotoLibrary {
        var albums: [AlbumRow] = []
        var assets: [AssetSnapshot] = []
        for album in 0..<5 {
            let identifier = "album/same-\(album)"
            albums.append(AlbumRow(
                id: album + 1, localIdentifier: identifier, title: "Same", type: "user", subtype: "regular", assetCount: 500
            ))
            for n in 0..<500 {
                let serial = album * 500 + n
                assets.append(snapshot(
                    id: 10_000 + serial, localIdentifier: "SAME-\(serial)/L0/001", filename: "same-\(serial).jpg",
                    albums: [identifier], secondsAgo: Double((5 - album) * 1_000 + n)
                ))
            }
        }
        return FakePhotoLibrary(albums: albums, assets: assets)
    }
}
