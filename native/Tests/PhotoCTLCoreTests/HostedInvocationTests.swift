import Testing
import PhotoCTLCore

struct HostedInvocationTests {
    @Test func albumsKindAndType() throws {
        let kind = try HostedInvocation.parse(["albums", "--kind", "smart", "--json"])
        #expect(kind.json)
        if case .albums(let query) = kind.command {
            #expect(query.type == .smart)
        } else {
            Issue.record("expected albums")
        }
        let alias = try HostedInvocation.parse(["albums", "--type", "user", "--limit", "3"])
        if case .albums(let query) = alias.command {
            #expect(query.type == .user)
            #expect(query.limit == 3)
        } else {
            Issue.record("expected albums")
        }
    }

    @Test func showRequiresId() {
        do {
            _ = try HostedInvocation.parse(["show"])
            Issue.record("expected missing id")
        } catch let error as PhotoCTLError {
            #expect(error.code == "missing_argument")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func searchAcceptsCliAliases() throws {
        let invocation = try HostedInvocation.parse([
            "search", "IMG_1001",
            "--type", "image",
            "--favorites",
            "--near", "40.7,-74.0",
            "--radius", "2",
            "--limit", "10",
            "--subtype", "screenshot",
            "--sort", "modified",
            "--icloud",
            "--images",
            "--image-width", "512",
        ])
        #expect(invocation.iCloud)
        #expect(invocation.images)
        #expect(invocation.imageWidth == 512)
        if case .search(let query) = invocation.command {
            #expect(query.text == "IMG_1001")
            #expect(query.asset.mediaType == .photo)
            #expect(query.asset.favorite == true)
            #expect(query.near?.latitude == 40.7)
            #expect(query.radiusKilometers == 2)
            #expect(query.asset.limit == 10)
            #expect(query.asset.subtype == .screenshot)
            #expect(query.asset.sort == .modified)
        } else {
            Issue.record("expected search")
        }
    }

    @Test func albumFlagsAreExclusive() {
        do {
            _ = try HostedInvocation.parse(["search", "--album", "Holiday", "--album-id", "10"])
            Issue.record("expected exclusive album flags")
        } catch let error as PhotoCTLError {
            #expect(error.code == "invalid_argument")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func foldersAcceptParentAndLimit() throws {
        let byName = try HostedInvocation.parse(["folders", "--name", "Travel", "--limit", "4"])
        if case .folders(let query) = byName.command {
            #expect(query.parent == .name("Travel"))
            #expect(query.limit == 4)
        } else {
            Issue.record("expected folders")
        }
        let byId = try HostedInvocation.parse(["folders", "8"])
        if case .folders(let query) = byId.command {
            #expect(query.parent == .identifier("8"))
        } else {
            Issue.record("expected folders")
        }
    }

    @Test func recentAcceptsDatesAndOffset() throws {
        let invocation = try HostedInvocation.parse([
            "recent", "--since", "2026-09-17", "--until", "2026-09-17", "--offset", "2", "--limit", "10",
        ])
        if case .recent(let query) = invocation.command {
            #expect(query.asset.offset == 2)
            #expect(query.asset.limit == 10)
            #expect(query.asset.createdAfter != nil)
            #expect(query.asset.createdBefore != nil)
        } else {
            Issue.record("expected recent")
        }
    }

    @Test func writeVerbsAreReadOnly() {
        do {
            _ = try HostedInvocation.parse(["delete"])
            Issue.record("expected read_only")
        } catch let error as PhotoCTLError {
            #expect(error.code == "read_only")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    // MARK: - Sort

    @Test func modifiedSortsByModificationDate() throws {
        for word in ["modified", "Modified"] {
            let invocation = try HostedInvocation.parse(["recent", "--sort", word])
            if case .recent(let query) = invocation.command {
                #expect(query.asset.sort == .modified)
                #expect(query.asset.sort.photosKey == "modificationDate")
            } else {
                Issue.record("expected recent")
            }
        }
    }

    @Test func addedSortsByTheDateAddedNotTheDateModified() throws {
        // `added` used to be a second name for `modified`.
        let invocation = try HostedInvocation.parse(["recent", "--sort", "added"])
        guard case .recent(let query) = invocation.command else {
            Issue.record("expected recent")
            return
        }
        #expect(query.asset.sort == .added)
        #expect(query.asset.sort.photosKey == "addedDate")
    }

    // MARK: - `--flag=value`

    @Test func attachedValuesReadTheSameAsSeparateOnes() throws {
        // The client's parser accepts `--limit=5` and forwards it as typed;
        // the host refused it as "Unexpected argument --limit=5."
        let attached = try HostedInvocation.parse([
            "search", "IMG", "--limit=5", "--offset=2", "--since=2026-09-01", "--until=2026-09-20",
            "--sort=modified", "--near=-33.86,151.21", "--radius-km=3", "--type=video",
            "--image-width=512", "--format=json",
        ])
        let separate = try HostedInvocation.parse([
            "search", "IMG", "--limit", "5", "--offset", "2", "--since", "2026-09-01", "--until", "2026-09-20",
            "--sort", "modified", "--near", "-33.86,151.21", "--radius-km", "3", "--type", "video",
            "--image-width", "512", "--format", "json",
        ])
        #expect(attached == separate)
        #expect(attached.json)
        #expect(attached.imageWidth == 512)
        let albums = try HostedInvocation.parse(["albums", "--kind=smart", "--limit=3"])
        let albumsSeparate = try HostedInvocation.parse(["albums", "--kind", "smart", "--limit", "3"])
        #expect(albums == albumsSeparate)
        let folders = try HostedInvocation.parse(["folders", "--name=Travel"])
        let foldersSeparate = try HostedInvocation.parse(["folders", "--name", "Travel"])
        #expect(folders == foldersSeparate)
    }

    @Test func anAttachedValueSplitsAtTheFirstEqualsOnly() throws {
        let invocation = try HostedInvocation.parse(["search", "--album=A=B"])
        if case .search(let query) = invocation.command {
            #expect(query.album == .name("A=B"))
        } else {
            Issue.record("expected search")
        }
    }

    @Test func aValueThatLooksLikeAFlagIsStillTheValue() throws {
        // An album titled "--json" was read as the output flag, leaving
        // `--album` with no value.
        let invocation = try HostedInvocation.parse(["search", "--album=--json", "--limit", "5"])
        #expect(!invocation.json)
        if case .search(let query) = invocation.command {
            #expect(query.album == .name("--json"))
            #expect(query.asset.limit == 5)
        } else {
            Issue.record("expected search")
        }
    }

    @Test func anUnknownAttachedFlagIsRefusedByItsOwnName() {
        do {
            _ = try HostedInvocation.parse(["recent", "--bogus=1"])
            Issue.record("expected a refusal")
        } catch let error as PhotoCTLError {
            #expect(error.code == "invalid_argument")
            #expect(error.message.contains("--bogus=1"))
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func anAttachedFlagAfterTheSeparatorIsText() throws {
        let invocation = try HostedInvocation.parse(["search", "--", "--limit=5"])
        if case .search(let query) = invocation.command {
            #expect(query.text == "--limit=5")
            #expect(query.asset.limit == AssetQuery.defaultLimit)
        } else {
            Issue.record("expected search")
        }
    }

    // MARK: - Arguments that cannot mean anything

    @Test func aRadiusWithoutNearIsRefusedWhateverItsValue() {
        // `--radius-km 1` matched the default and slipped through.
        for value in ["1", "1.0", "2"] {
            do {
                _ = try HostedInvocation.parse(["search", "IMG", "--radius-km", value])
                Issue.record("expected a refusal for \(value)")
            } catch let error as PhotoCTLError {
                #expect(error.code == "invalid_argument")
                #expect(error.message.contains("--near"))
            } catch {
                Issue.record("unexpected \(error)")
            }
        }
    }

    /// The refusal says 0.001...1000, and the MCP schema's minimum is 0.001.
    @Test func aRadiusBelowOneMetreIsRefused() throws {
        #expect(throws: PhotoCTLError.invalidArgument("radius-km", "expected 0.001...1000")) {
            try HostedInvocation.parse(["search", "--near", "0,0", "--radius-km", "0.0001"])
        }
        _ = try HostedInvocation.parse(["search", "--near", "0,0", "--radius-km", "0.001"])
    }

    @Test func aDateRangeThatEndsBeforeItStartsIsRefused() {
        let cases: [[String]] = [
            ["recent", "--since", "2026-09-10", "--until", "2026-09-01"],
            ["search", "IMG", "--since", "2026-09-10 12:00", "--until", "2026-09-10 11:59"],
        ]
        for argv in cases {
            do {
                _ = try HostedInvocation.parse(argv)
                Issue.record("expected a refusal for \(argv)")
            } catch let error as PhotoCTLError {
                #expect(error.code == "invalid_argument")
                #expect(error.message.contains("--since is after --until"))
            } catch {
                Issue.record("unexpected \(error)")
            }
        }
    }

    /// `--days` sets both ends of the range, so whichever came last won and
    /// the other was dropped without a word.
    @Test(arguments: [
        ["recent", "--days", "7", "--since", "2020-01-01"],
        ["search", "IMG", "--since", "2020-01-01", "--days", "7"],
        ["favorites", "--days", "7", "--until", "2026-01-01"],
        ["duplicates", "--since", "2020-01-01", "--days", "7"],
        ["duplicates", "--days", "7", "--until", "2026-01-01"],
    ])
    func daysWithAnotherDateTakenIsRefused(argv: [String]) {
        #expect(throws: PhotoCTLError.invalidArgument("days", "use --days, or --since and --until, not both")) {
            try HostedInvocation.parse(argv)
        }
    }

    @Test func aRangeOfOneMomentStillParses() throws {
        _ = try HostedInvocation.parse(["recent", "--since", "2026-09-10 12:00", "--until", "2026-09-10 12:00"])
    }

    // MARK: - `--` ends the flags

    @Test func searchTextAfterASeparatorIsTextNotAFlag() throws {
        let invocation = try HostedInvocation.parse([
            "search", "--json", "--limit", "5", "--", "--hidden",
        ])
        #expect(invocation.json)
        if case .search(let query) = invocation.command {
            #expect(query.text == "--hidden")
            #expect(query.asset.hiddenOnly == false)
            #expect(query.asset.limit == 5)
        } else {
            Issue.record("expected search")
        }
    }

    @Test func everyWordAfterTheSeparatorJoinsTheSearchText() throws {
        let invocation = try HostedInvocation.parse(["search", "--", "IMG 1001", "--local"])
        if case .search(let query) = invocation.command {
            #expect(query.text == "IMG 1001 --local")
            #expect(query.asset.availability == nil)
        } else {
            Issue.record("expected search")
        }
    }

    @Test func anIdentifierAfterTheSeparatorIsStillAnIdentifier() throws {
        let invocation = try HostedInvocation.parse(["show", "--", "42"])
        if case .show(let token) = invocation.command {
            #expect(token == "42")
        } else {
            Issue.record("expected show")
        }
    }

    @Test func aFolderNamedLikeAFlagIsStillAFolder() throws {
        let invocation = try HostedInvocation.parse(["folders", "--", "--Travel"])
        if case .folders(let query) = invocation.command {
            #expect(query.parent == .name("--Travel"))
        } else {
            Issue.record("expected folders")
        }
    }

    @Test(arguments: ["recent", "favorites", "stats", "albums"])
    func aVerbWithNoTextRefusesWordsAfterTheSeparator(verb: String) {
        do {
            _ = try HostedInvocation.parse([verb, "--", "beach"])
            Issue.record("expected \(verb) to refuse text")
        } catch let error as PhotoCTLError {
            #expect(error.code == "invalid_argument")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func aTrailingSeparatorWithNothingAfterItIsHarmless() throws {
        let invocation = try HostedInvocation.parse(["search", "--limit", "3", "--"])
        if case .search(let query) = invocation.command {
            #expect(query.text == nil)
            #expect(query.asset.limit == 3)
        } else {
            Issue.record("expected search")
        }
    }

    @Test func localCommandIsUnknownOnHost() {
        do {
            _ = try HostedInvocation.parse(["doctor"])
            Issue.record("expected unknown_command")
        } catch let error as PhotoCTLError {
            #expect(error.code == "unknown_command")
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func datesThatDoNotExistAreRefusedBeforeAnyLibraryRead() {
        for argv in [
            ["recent", "--since", "2026-13-45"],
            ["recent", "--until", "2026-02-29"],
            ["search", "trip", "--since", "2026-04-31"],
        ] {
            do {
                _ = try HostedInvocation.parse(argv)
                Issue.record("expected a refusal for \(argv)")
            } catch let error as PhotoCTLError {
                #expect(error.code == "invalid_argument")
                #expect(error.exitCode == 2)
            } catch {
                Issue.record("unexpected \(error)")
            }
        }
    }

    @Test func aLeapDayStillReachesTheQuery() throws {
        let invocation = try HostedInvocation.parse(["recent", "--since", "2024-02-29"])
        if case .recent(let query) = invocation.command {
            #expect(query.asset.createdAfter != nil)
        } else {
            Issue.record("expected recent")
        }
    }
}
