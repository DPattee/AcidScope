import AcidScopeProtocol
import Foundation
import Testing
@testable import AcidScopePresets

struct PlaylistControllerTests {
    private static func repoPresetsDir() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ThirdParty/Presets", isDirectory: true)
    }

    private func tempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-playlist-test-\(UUID().uuidString)", isDirectory: true)
    }

    @Test func parsesFilenameTagsAndPreservesAuthorAndTitle() {
        let bracketed = PresetManager.parseFileName("Geiss - Plasma Vortex [Retro, Neon]")
        #expect(bracketed.author == "Geiss")
        #expect(bracketed.title == "Plasma Vortex [Retro, Neon]")
        #expect(bracketed.tags.isEmpty)

        let hashed = PresetManager.parseFileName("Milk - Star Field #Chill #Ambient")
        #expect(hashed.author == "Milk")
        #expect(hashed.title == "Star Field #Chill #Ambient")
        #expect(hashed.tags.isEmpty)

        let mixed = PresetManager.parseFileName("Tunnel [Warp] #psychedelic")
        #expect(mixed.author == nil)
        #expect(mixed.title == "Tunnel [Warp] #psychedelic")
        #expect(mixed.tags.isEmpty)

        let onlyTags = PresetManager.parseFileName("[retro]")
        #expect(onlyTags.author == nil)
        #expect(onlyTags.title == "[retro]")
        #expect(onlyTags.tags.isEmpty)

        let plain = PresetManager.parseFileName("SimplePreset")
        #expect(plain.author == nil)
        #expect(plain.title == "SimplePreset")
        #expect(plain.tags.isEmpty)
    }

    @Test func normalizesTags() {
        #expect(PresetManager.normalizeTag("  #Retro  ") == "retro")
        #expect(PresetManager.normalizeTag("  Chill   Vibes ") == "chill vibes")
        #expect(PresetManager.normalizeTag("   ###   ") == nil)
        #expect(PresetManager.normalizeTags(["#Neon", "neon", "  Chill  Vibes ", "", "alpha"]) == ["alpha", "chill vibes", "neon"])
    }

    @Test func tagMutationsFilterSearchAndPersistIncludingRemovingFilenameTags() throws {
        let root = tempDir()
        let folder = root.appendingPathComponent("Pack", isDirectory: true)
        let storeURL = root.appendingPathComponent("preset-library.json")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sample = try Data(contentsOf: Self.repoPresetsDir().appendingPathComponent("AcidScope - Neon Oscilloscope.milk"))
        try sample.write(to: folder.appendingPathComponent("Artist - Tagged [Retro, Glow] #2.milk"))
        try sample.write(to: folder.appendingPathComponent("Artist - Plain.milk"))

        let manager = PresetManager(bundledFolder: nil, storeURL: storeURL, accessProvider: DirectPresetFolderAccessProvider(initialFolders: [folder]), enableFileWatcher: false)
        _ = manager.rescan()

        let all = manager.list()
        #expect(all.count == 2)
        let tagged = try #require(all.first { $0.title == "Tagged [Retro, Glow] #2" })
        let plain = try #require(all.first { $0.title == "Plain" })
        #expect(tagged.tags.isEmpty)
        #expect(plain.tags.isEmpty)

        // Manually assign tags to exercise tag filtering, querying, and persistence
        _ = manager.setTags(["retro", "glow", "synth"], for: tagged.id)
        #expect(manager.list().first { $0.id == tagged.id }?.tags == ["glow", "retro", "synth"])

        // Filter & query by tag
        #expect(manager.list(tag: "#RETRO").map(\.id) == [tagged.id])
        #expect(manager.list(tags: ["glow", "synth"]).map(\.id) == [tagged.id])
        #expect(manager.list(tags: ["glow", "missing"]).isEmpty)
        #expect(manager.list(query: "synth").map(\.id) == [tagged.id])

        // Add & remove filename-derived tag
        _ = manager.addTag("Chill Vibes", to: plain.id)
        _ = manager.removeTag("glow", from: tagged.id)
        _ = manager.addTag("Chill Vibes", to: tagged.id)

        let summaries = manager.allTags()
        #expect(summaries.first { $0.tag == "chill vibes" }?.count == 2)
        #expect(summaries.first { $0.tag == "glow" } == nil)

        // Rename & delete tags
        #expect(manager.renameTag(from: "chill vibes", to: "Ambient") == 2)
        #expect(manager.allTags().first { $0.tag == "ambient" }?.count == 2)
        #expect(manager.allTags().first { $0.tag == "chill vibes" } == nil)

        #expect(manager.deleteTag("retro") == 1)
        #expect(manager.allTags().first { $0.tag == "retro" } == nil)

        // Remove all tags from previously filename-tagged preset and confirm persistence across reload
        _ = manager.setTags([], for: tagged.id)
        let reloaded = PresetManager(bundledFolder: nil, storeURL: storeURL, accessProvider: DirectPresetFolderAccessProvider(initialFolders: [folder]), enableFileWatcher: false)
        _ = reloaded.rescan()
        #expect(reloaded.list().first { $0.id == tagged.id }?.tags == [])
        #expect(reloaded.list().first { $0.id == plain.id }?.tags == ["ambient"])
    }

    @Test func playlistCRUDReorderAndActivePlaybackScoping() throws {
        let root = tempDir()
        let storeURL = root.appendingPathComponent("preset-library.json")
        defer { try? FileManager.default.removeItem(at: root) }

        let manager = PresetManager(bundledFolder: Self.repoPresetsDir(), storeURL: storeURL, enableFileWatcher: false)
        _ = manager.rescan()
        let all = manager.list()
        #expect(all.count >= 5)

        let p0 = all[0].id
        let p1 = all[1].id
        let p2 = all[2].id
        let p3 = all[3].id
        let outside = all[4].id

        // Create deduplicates & trims
        let created = try #require(manager.createPlaylist(name: "  Club Set  ", presetIds: [p2, p0, p2, ""]))
        #expect(created.name == "Club Set")
        #expect(created.presetIds == [p2, p0])

        // Add & preserve custom order
        let added = try #require(manager.addPresets([p1, p0, p3], toPlaylist: created.id))
        #expect(added.presetIds == [p2, p0, p1, p3])
        #expect(manager.list(playlistId: created.id).map(\.id) == [p2, p0, p1, p3])

        // Reorder: move index 3 (p3) to index 1 -> [p2, p3, p0, p1]
        let moved = try #require(manager.movePresets(inPlaylist: created.id, fromOffsets: IndexSet(integer: 3), toOffset: 1))
        #expect(moved.presetIds == [p2, p3, p0, p1])

        // Remove p0 -> [p2, p3, p1]
        let removed = try #require(manager.removePresets([p0], fromPlaylist: created.id))
        #expect(removed.presetIds == [p2, p3, p1])

        // Rename & duplicate
        let renamed = try #require(manager.renamePlaylist(id: created.id, name: "Peak Hour"))
        #expect(renamed.name == "Peak Hour")
        let duplicate = try #require(manager.duplicatePlaylist(id: created.id))
        #expect(duplicate.name == "Peak Hour Copy")
        #expect(duplicate.presetIds == [p2, p3, p1])
        #expect(duplicate.id != created.id)

        // Activate playlist and verify sequential, wrap, previous, shuffle, and random scoping
        #expect(manager.setActivePlaylist(id: created.id))
        #expect(manager.activePlaylistId == created.id)

        // Quarantine p3 to verify active playlist skips quarantined entries
        _ = manager.quarantine(pathOrId: p3, reason: "broken shader")

        // Playable order inside playlist is [p2, p1]
        #expect(manager.select(id: p2)?.info.id == p2)
        #expect(manager.next()?.info.id == p1)
        #expect(manager.next()?.info.id == p2) // wraps inside playlist
        #expect(manager.previous()?.info.id == p1) // walks history back to p1

        // Random stays strictly inside playlist (never picks `outside` or quarantined `p3`)
        for _ in 0..<10 {
            let pick = try #require(manager.random())
            #expect([p2, p1].contains(pick.info.id))
            #expect(pick.info.id != outside)
            #expect(pick.info.id != p3)
        }

        // Shuffled next stays strictly inside playlist
        manager.isShuffled = true
        for _ in 0..<10 {
            let pick = try #require(manager.next())
            #expect([p2, p1].contains(pick.info.id))
        }

        // Persistence round-trip
        let reloaded = PresetManager(bundledFolder: Self.repoPresetsDir(), storeURL: storeURL, enableFileWatcher: false)
        _ = reloaded.rescan()
        #expect(reloaded.playlists.count == 2)
        #expect(reloaded.activePlaylistId == created.id)
        #expect(reloaded.playlist(id: created.id)?.name == "Peak Hour")
        #expect(reloaded.playlist(id: created.id)?.presetIds == [p2, p3, p1])

        // Deleting active playlist clears activePlaylistId
        #expect(reloaded.deletePlaylist(id: created.id))
        #expect(reloaded.activePlaylistId == nil)
        #expect(reloaded.deletePlaylist(id: "does-not-exist") == false)
    }

    @Test func legacyStoreDataDecodesWithoutTagsOrPlaylists() throws {
        let root = tempDir()
        let storeURL = root.appendingPathComponent("preset-library.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let legacyJSON = """
        {
          "favoriteIds": ["fav-1"],
          "playCounts": {"fav-1": 4},
          "quarantined": {"bad-1": "compile error"},
          "userFolders": ["/tmp/custom"]
        }
        """
        try Data(legacyJSON.utf8).write(to: storeURL)

        let loaded = PresetStore.load(from: storeURL)
        #expect(loaded.favoriteIds == ["fav-1"])
        #expect(loaded.quarantined == ["bad-1": "compile error"])
        #expect(loaded.userFolders == ["/tmp/custom"])
        #expect(loaded.tagsByPresetId.isEmpty)
        #expect(loaded.playlists.isEmpty)
        #expect(loaded.activePlaylistId == nil)

        PresetStore.save(loaded, to: storeURL)
        let savedJSON = try String(contentsOf: storeURL, encoding: .utf8)
        #expect(!savedJSON.contains("\"playCounts\""))
    }

    @Test func movePresetsAdjustsDestinationIndexProperly() {
        var playlists = [PresetPlaylist(id: "pl-1", name: "Test", presetIds: ["a", "b", "c", "d"])]

        // Move first item past third item ("a" -> after "c")
        _ = PlaylistController.movePresets(in: "pl-1", fromOffsets: IndexSet(integer: 0), toOffset: 3, in: &playlists)
        #expect(playlists[0].presetIds == ["b", "c", "a", "d"])

        // Move last item to front
        _ = PlaylistController.movePresets(in: "pl-1", fromOffsets: IndexSet(integer: 3), toOffset: 0, in: &playlists)
        #expect(playlists[0].presetIds == ["d", "b", "c", "a"])

        // Previous wraps when current is first item
        #expect(PlaylistController.previousPresetId(currentId: "d", playableIds: ["d", "b", "c", "a"]) == "a")
    }

    @Test func moveVisiblePresetsPreservesMissingIds() throws {
        // Without missing IDs: forward and backward moves
        var dense = [PresetPlaylist(id: "pl-dense", name: "Dense", presetIds: ["a", "b", "c", "d"])]
        _ = PlaylistController.moveVisiblePresets(
            in: "pl-dense",
            visiblePresetIds: ["a", "b", "c", "d"],
            fromOffsets: IndexSet(integer: 0),
            toOffset: 3,
            in: &dense
        )
        #expect(dense[0].presetIds == ["b", "c", "a", "d"])

        _ = PlaylistController.moveVisiblePresets(
            in: "pl-dense",
            visiblePresetIds: ["b", "c", "a", "d"],
            fromOffsets: IndexSet(integer: 3),
            toOffset: 0,
            in: &dense
        )
        #expect(dense[0].presetIds == ["d", "b", "c", "a"])

        // With missing IDs before, between, and after visible presets
        var sparse = [PresetPlaylist(id: "pl-sparse", name: "Sparse", presetIds: ["missing-0", "a", "missing-1", "b", "c", "missing-2"])]
        _ = PlaylistController.moveVisiblePresets(
            in: "pl-sparse",
            visiblePresetIds: ["a", "b", "c"],
            fromOffsets: IndexSet(integer: 2),
            toOffset: 0,
            in: &sparse
        )
        #expect(sparse[0].presetIds == ["missing-0", "c", "missing-1", "a", "b", "missing-2"])

        _ = PlaylistController.moveVisiblePresets(
            in: "pl-sparse",
            visiblePresetIds: ["c", "a", "b"],
            fromOffsets: IndexSet(integer: 0),
            toOffset: 3,
            in: &sparse
        )
        #expect(sparse[0].presetIds == ["missing-0", "a", "missing-1", "b", "c", "missing-2"])

        // PresetManager persistence wrapper
        let root = tempDir()
        let storeURL = root.appendingPathComponent("preset-library.json")
        defer { try? FileManager.default.removeItem(at: root) }

        let manager = PresetManager(bundledFolder: Self.repoPresetsDir(), storeURL: storeURL, enableFileWatcher: false)
        _ = manager.rescan()
        let all = manager.list()
        #expect(all.count >= 3)
        let p0 = all[0].id
        let p1 = all[1].id
        let p2 = all[2].id

        let created = try #require(manager.createPlaylist(name: "Sparse Set", presetIds: ["stale-a", p0, "stale-b", p1, p2]))
        let updated = try #require(manager.moveVisiblePresets(
            inPlaylist: created.id,
            visiblePresetIds: [p0, p1, p2],
            fromOffsets: IndexSet(integer: 2),
            toOffset: 0
        ))
        #expect(updated.presetIds == ["stale-a", p2, "stale-b", p0, p1])

        let reloaded = PresetManager(bundledFolder: Self.repoPresetsDir(), storeURL: storeURL, enableFileWatcher: false)
        _ = reloaded.rescan()
        #expect(reloaded.playlist(id: created.id)?.presetIds == ["stale-a", p2, "stale-b", p0, p1])
    }

    @Test func favoritesSyncWithFavoriteTagAcrossMutationsAndReload() throws {
        let root = tempDir()
        let storeURL = root.appendingPathComponent("preset-library.json")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let manager = PresetManager(bundledFolder: Self.repoPresetsDir(), storeURL: storeURL, enableFileWatcher: false)
        _ = manager.rescan()
        let all = manager.list()
        #expect(all.count >= 3)
        let p0 = all[0].id
        let p1 = all[1].id
        let p2 = all[2].id

        // Existing tag is preserved when favoriting
        _ = manager.addTag("neon", to: p0)
        let fav = try #require(manager.setFavorite(id: p0, isFavorite: true))
        #expect(fav.isFavorite == true)
        #expect(fav.tags == ["favorite", "neon"])
        #expect(manager.allTags().first { $0.tag == PresetManager.favoriteTag }?.count == 1)
        #expect(manager.list(tag: "Favorite").map(\.id) == [p0])

        // Removing favorite removes only the favorite tag and persists across reload
        let unfav = try #require(manager.toggleFavorite(id: p0))
        #expect(unfav.isFavorite == false)
        #expect(unfav.tags == ["neon"])
        #expect(manager.allTags().first { $0.tag == PresetManager.favoriteTag } == nil)

        let reloadedAfterUnfav = PresetManager(bundledFolder: Self.repoPresetsDir(), storeURL: storeURL, enableFileWatcher: false)
        _ = reloadedAfterUnfav.rescan()
        let reloadedP0 = try #require(reloadedAfterUnfav.list().first { $0.id == p0 })
        #expect(reloadedP0.isFavorite == false)
        #expect(reloadedP0.tags == ["neon"])

        // Legacy store with favoriteIds and no tagsByPresetId syncs favorite tag on rescan
        let legacyStoreURL = root.appendingPathComponent("legacy-favorites.json")
        let legacyJSON = """
        {
          "favoriteIds": ["\(p1)"]
        }
        """
        try Data(legacyJSON.utf8).write(to: legacyStoreURL)
        let legacyManager = PresetManager(bundledFolder: Self.repoPresetsDir(), storeURL: legacyStoreURL, enableFileWatcher: false)
        _ = legacyManager.rescan()
        let legacyP1 = try #require(legacyManager.list().first { $0.id == p1 })
        #expect(legacyP1.isFavorite == true)
        #expect(legacyP1.tags == [PresetManager.favoriteTag])
        #expect(legacyManager.list(tag: "Favorite").map(\.id) == [p1])

        // Bidirectional tag edits: addTag, removeTag, deleteTag, renameTag
        let taggedFav = try #require(manager.addTag("Favorite", to: p2))
        #expect(taggedFav.isFavorite == true)
        #expect(taggedFav.tags == [PresetManager.favoriteTag])
        #expect(manager.list(favoritesOnly: true).map(\.id) == [p2])

        let untaggedFav = try #require(manager.removeTag("favorite", from: p2))
        #expect(untaggedFav.isFavorite == false)
        #expect(untaggedFav.tags.isEmpty)
        #expect(manager.list(favoritesOnly: true).isEmpty)

        _ = manager.setFavorite(id: p1, isFavorite: true)
        #expect(manager.deleteTag("favorite") == 1)
        let afterDelete = try #require(manager.list().first { $0.id == p1 })
        #expect(afterDelete.isFavorite == false)
        #expect(afterDelete.tags.isEmpty)
        #expect(manager.list(favoritesOnly: true).isEmpty)

        _ = manager.setFavorite(id: p1, isFavorite: true)
        #expect(manager.renameTag(from: "favorite", to: "best") == 1)
        let afterRename = try #require(manager.list().first { $0.id == p1 })
        #expect(afterRename.isFavorite == false)
        #expect(afterRename.tags == ["best"])
        #expect(manager.list(favoritesOnly: true).isEmpty)
    }

    @Test func presetAndPlaylistSlugsDisambiguateAndResolveBySlug() throws {
        let root = tempDir()
        let folderA = root.appendingPathComponent("Alpha", isDirectory: true)
        let folderB = root.appendingPathComponent("Beta", isDirectory: true)
        let storeURL = root.appendingPathComponent("preset-library.json")
        try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let sample = try Data(contentsOf: Self.repoPresetsDir().appendingPathComponent("AcidScope - Neon Oscilloscope.milk"))
        try sample.write(to: folderA.appendingPathComponent("Artist - Tunnel 🚀.milk"))
        try sample.write(to: folderB.appendingPathComponent("Artist - Tunnel!!.milk"))

        let manager = PresetManager(
            bundledFolder: nil,
            storeURL: storeURL,
            accessProvider: DirectPresetFolderAccessProvider(initialFolders: [folderA, folderB]),
            enableFileWatcher: false
        )
        _ = manager.rescan()

        let presets = manager.list()
        #expect(presets.count == 2)
        let first = presets[0]
        let second = presets[1]
        #expect(first.slug == "tunnel")
        #expect(second.slug == "tunnel-2")
        #expect(AcidScopeSlug.isValid(first.slug))
        #expect(AcidScopeSlug.isValid(second.slug))

        // Metadata mutations preserve disambiguated slug
        let favSecond = try #require(manager.setFavorite(id: second.id, isFavorite: true))
        #expect(favSecond.slug == "tunnel-2")
        let selectedSecond = try #require(manager.select(id: "tunnel-2"))
        #expect(selectedSecond.info.id == second.id)
        #expect(selectedSecond.info.slug == "tunnel-2")
        #expect(manager.preset(matching: "tunnel")?.id == first.id)
        #expect(manager.preset(matching: "tunnel-2")?.id == second.id)
        #expect(manager.preset(matching: "TUNNEL-2")?.id == second.id)
        #expect(manager.list(query: "tunnel-2").map(\.id) == [second.id])
        #expect(manager.preset(matching: "🔥🔥🔥") == nil)

        // Playlist slug creation, disambiguation, rename, duplicate, and preservation on item edits
        let pl1 = try #require(manager.createPlaylist(name: "Club Set 🔥", presetIds: [first.id]))
        let pl2 = try #require(manager.createPlaylist(name: "Club Set!!", presetIds: [second.id]))
        let plEmoji = try #require(manager.createPlaylist(name: "🔥🔥🔥", presetIds: [first.id]))
        #expect(pl1.slug == "club-set")
        #expect(pl2.slug == "club-set-2")
        #expect(plEmoji.slug == "playlist-\(plEmoji.id.prefix(8))")
        #expect(AcidScopeSlug.isValid(plEmoji.slug))

        // Item edits preserve disambiguated slug
        let pl2Added = try #require(manager.addPresets([first.id], toPlaylist: pl2.id))
        #expect(pl2Added.slug == "club-set-2")
        let pl2Moved = try #require(manager.movePresets(inPlaylist: pl2.id, fromOffsets: IndexSet(integer: 1), toOffset: 0))
        #expect(pl2Moved.slug == "club-set-2")
        let pl2Removed = try #require(manager.removePresets([first.id], fromPlaylist: pl2.id))
        #expect(pl2Removed.slug == "club-set-2")

        // Lookup, list(playlistId:), and setActivePlaylist(id:) resolve by slug & store canonical ID
        #expect(manager.playlist(matching: "club-set")?.id == pl1.id)
        #expect(manager.playlist(matching: "club-set-2")?.id == pl2.id)
        #expect(manager.playlist(matching: "Club Set 🔥")?.id == pl1.id)
        #expect(manager.playlist(matching: "🔥🔥🔥") == nil)
        #expect(manager.list(playlistId: "club-set-2").map(\.id) == [second.id])
        #expect(manager.setActivePlaylist(id: "club-set-2"))
        #expect(manager.activePlaylistId == pl2.id)

        // Duplicate disambiguates slug
        let dup = try #require(manager.duplicatePlaylist(id: pl1.id, newName: "Club Set ✨"))
        #expect(dup.slug == "club-set-3")

        // Rename updates slug and avoids collisions with other playlists
        let renamedToCollision = try #require(manager.renamePlaylist(id: dup.id, name: "Club Set?"))
        #expect(renamedToCollision.slug == "club-set-3")
        let renamedUnique = try #require(manager.renamePlaylist(id: dup.id, name: "Don't Stop 80's!"))
        #expect(renamedUnique.slug == "dont-stop-80s")

        // Legacy playlist store JSON without slug migrates cleanly and disambiguates duplicates
        let legacyStoreURL = root.appendingPathComponent("legacy-playlists.json")
        let legacyJSON = """
        {
          "playlists": [
            {
              "id": "legacy-1",
              "name": "Late Night 🌙",
              "presetIds": [],
              "createdAt": "2024-12-21T00:00:00Z",
              "updatedAt": "2024-12-21T00:00:00Z"
            },
            {
              "id": "legacy-2",
              "name": "Late Night!!",
              "presetIds": [],
              "createdAt": "2024-12-21T00:00:00Z",
              "updatedAt": "2024-12-21T00:00:00Z"
            }
          ]
        }
        """
        try Data(legacyJSON.utf8).write(to: legacyStoreURL)
        let legacyManager = PresetManager(bundledFolder: nil, storeURL: legacyStoreURL, enableFileWatcher: false)
        #expect(legacyManager.playlists.map(\.slug) == ["late-night", "late-night-2"])
        #expect(legacyManager.playlist(matching: "late-night-2")?.id == "legacy-2")
    }

    @Test func reorderPlaylistsPersistsOrderAndPreservesActivePlaylist() throws {
        var list = [
            PresetPlaylist(id: "pl-a", slug: "warmup", name: "Warmup", presetIds: ["p1"]),
            PresetPlaylist(id: "pl-b", slug: "peak", name: "Peak", presetIds: ["p2"]),
            PresetPlaylist(id: "pl-c", slug: "cooldown", name: "Cooldown", presetIds: ["p3"])
        ]

        // Empty or out-of-bounds offsets return false and leave list unchanged
        #expect(PlaylistController.movePlaylists(fromOffsets: IndexSet(), toOffset: 0, in: &list) == false)
        #expect(PlaylistController.movePlaylists(fromOffsets: IndexSet(integer: 99), toOffset: 0, in: &list) == false)
        #expect(list.map(\.id) == ["pl-a", "pl-b", "pl-c"])

        // Move first playlist past second -> [pl-b, pl-a, pl-c]
        #expect(PlaylistController.movePlaylists(fromOffsets: IndexSet(integer: 0), toOffset: 2, in: &list) == true)
        #expect(list.map(\.id) == ["pl-b", "pl-a", "pl-c"])

        // Move last playlist to front -> [pl-c, pl-b, pl-a]
        #expect(PlaylistController.movePlaylists(fromOffsets: IndexSet(integer: 2), toOffset: 0, in: &list) == true)
        #expect(list.map(\.id) == ["pl-c", "pl-b", "pl-a"])
        #expect(list.map(\.slug) == ["cooldown", "peak", "warmup"])
        #expect(list[0].presetIds == ["p3"])

        // PresetManager persistence & active playlist preservation
        let root = tempDir()
        let storeURL = root.appendingPathComponent("preset-library.json")
        defer { try? FileManager.default.removeItem(at: root) }

        let manager = PresetManager(bundledFolder: nil, storeURL: storeURL, enableFileWatcher: false)
        let first = try #require(manager.createPlaylist(name: "First", presetIds: ["p1"]))
        let second = try #require(manager.createPlaylist(name: "Second", presetIds: ["p2"]))
        let third = try #require(manager.createPlaylist(name: "Third", presetIds: ["p3"]))
        #expect(manager.setActivePlaylist(id: second.id))

        #expect(manager.movePlaylists(fromOffsets: IndexSet(integer: 2), toOffset: 0) == true)
        #expect(manager.playlists.map(\.id) == [third.id, first.id, second.id])
        #expect(manager.activePlaylistId == second.id)

        let reloaded = PresetManager(bundledFolder: nil, storeURL: storeURL, enableFileWatcher: false)
        #expect(reloaded.playlists.map(\.id) == [third.id, first.id, second.id])
        #expect(reloaded.playlists.map(\.slug) == [third.slug, first.slug, second.slug])
        #expect(reloaded.activePlaylistId == second.id)
    }
}
