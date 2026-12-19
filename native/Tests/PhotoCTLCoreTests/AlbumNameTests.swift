import Testing
import PhotoCTLCore

struct AlbumNameTests {
    private let albums = [
        AlbumRow(id: 1, localIdentifier: "a/1", title: "Holiday", type: "user", subtype: "regular", assetCount: 1),
        AlbumRow(id: 2, localIdentifier: "a/2", title: "holiday", type: "user", subtype: "regular", assetCount: 1),
        AlbumRow(id: 3, localIdentifier: "a/3", title: "Vacances", type: "user", subtype: "regular", assetCount: 1),
    ]

    @Test func exactBeatsCaseInsensitive() throws {
        let chosen = try AlbumNames.resolve(query: "Holiday", items: albums, title: \.title, candidate: \.candidate)
        #expect(chosen.id == 1)
    }

    @Test func caseInsensitiveWhenNoExact() throws {
        let items = Array(albums.suffix(2))
        let chosen = try AlbumNames.resolve(query: "HOLIDAY", items: items, title: \.title, candidate: \.candidate)
        #expect(chosen.title == "holiday")
    }

    @Test func normalizedNarrowNoBreakSpaceMatch() throws {
        let nnbsp = "\u{202F}"
        let items = [
            AlbumRow(
                id: 6,
                localIdentifier: "a/6",
                title: "Recents\(nnbsp)AM",
                type: "user",
                subtype: "regular",
                assetCount: 1
            ),
        ]
        let chosen = try AlbumNames.resolve(
            query: "Recents AM",
            items: items,
            title: \.title,
            candidate: \.candidate
        )
        #expect(chosen.id == 6)
        #expect(AlbumNames.searchMatch(title: "Screen Recording 10:30\(nnbsp)AM", query: "10:30 AM"))
    }

    @Test func normalizedAccentMatch() throws {
        let items = [
            AlbumRow(id: 4, localIdentifier: "a/4", title: "Café", type: "user", subtype: "regular", assetCount: 1),
        ]
        let chosen = try AlbumNames.resolve(query: "Cafe", items: items, title: \.title, candidate: \.candidate)
        #expect(chosen.id == 4)
    }

    @Test func ambiguousRaisesCandidates() {
        let duplicates = [
            AlbumRow(id: 1, localIdentifier: "a/1", title: "Holiday", type: "user", subtype: "regular", assetCount: 1),
            AlbumRow(id: 5, localIdentifier: "a/5", title: "Holiday", type: "user", subtype: "regular", assetCount: 1),
        ]
        do {
            _ = try AlbumNames.resolve(query: "Holiday", items: duplicates, title: \.title, candidate: \.candidate)
            Issue.record("expected ambiguous_album")
        } catch let error as PhotoCTLError {
            #expect(error.code == "ambiguous_album")
            if case .ambiguousAlbum(_, let candidates, _) = error {
                #expect(candidates.count == 2)
            }
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    /// Folders resolve through here too. Two folders with one title used
    /// to be reported as an ambiguous album.
    @Test func anAmbiguousFolderIsCalledAFolder() {
        let folders = [
            FolderRow(id: 8, localIdentifier: "f/8", title: "Travel", type: "folder", childCount: 1),
            FolderRow(id: 9, localIdentifier: "f/9", title: "Travel", type: "folder", childCount: 2),
        ]
        do {
            _ = try AlbumNames.resolve(
                query: "Travel",
                items: folders,
                title: \.title,
                candidate: { AlbumCandidate(id: $0.id, localIdentifier: $0.localIdentifier, title: $0.title, type: $0.type) },
                noun: "Folder"
            )
            Issue.record("expected ambiguous_album")
        } catch let error as PhotoCTLError {
            #expect(error.code == "ambiguous_album")
            #expect(error.message == "Folder name Travel is ambiguous.")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func missingAlbumIsNotFound() {
        do {
            _ = try AlbumNames.resolve(query: "Missing", items: albums, title: \.title, candidate: \.candidate)
            Issue.record("expected not_found")
        } catch let error as PhotoCTLError {
            #expect(error.code == "not_found")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }
}
