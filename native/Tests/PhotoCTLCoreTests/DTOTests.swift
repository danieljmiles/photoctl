import Foundation
import Testing
import PhotoCTLCore

struct DTOTests {
    @Test func assetRowUsesCamelCaseKeys() throws {
        let row = AssetRow(
            id: 1,
            localIdentifier: "asset/beach",
            cloudIdentifier: nil,
            mediaType: "photo",
            pixelWidth: 100,
            pixelHeight: 80,
            favorite: true,
            originalFilename: "IMG_1001.HEIC"
        )
        let text = try JSONCoding.encodeToString(row, pretty: false)
        #expect(text.contains("\"localIdentifier\""))
        #expect(text.contains("\"mediaType\""))
        #expect(text.contains("\"pixelWidth\""))
        #expect(text.contains("\"originalFilename\""))
        #expect(!text.contains("local_identifier"))
    }

    @Test func datesUseLocalOffset() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let text = DateParser.isoString(date)
        #expect(text != nil)
        #expect(text?.contains("T") == true)
        #expect(text?.contains("Z") == false || TimeZone.current.secondsFromGMT(for: date) == 0)
    }

    @Test func statsKeysMatchContract() throws {
        let stats = StatsPayload(
            photos: 1, videos: 2, audio: 0, favorites: 1, hidden: 0,
            screenshots: 1, selfies: 0, panoramas: 0, livePhotos: 0, bursts: 0,
            userAlbums: 1, smartAlbums: 1, sharedAlbums: 2, limitedLibrary: false, authorization: "authorized"
        )
        let text = try JSONCoding.encodeToString(stats, pretty: false)
        for key in ["photos", "videos", "livePhotos", "userAlbums", "sharedAlbums", "limitedLibrary", "authorization"] {
            #expect(text.contains("\"\(key)\""))
        }
    }
}
