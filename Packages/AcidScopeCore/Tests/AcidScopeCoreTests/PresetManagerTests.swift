import Foundation
import Synchronization
import Testing
@testable import AcidScopePresets

struct PresetManagerTests {
    private static func repoPresetsDir() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ThirdParty/Presets", isDirectory: true)
    }

    private func tempStoreURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-preset-test-\(UUID().uuidString)")
            .appendingPathComponent("store.json")
    }

    @Test func parsesAuthorTitleAndComputesStableIDs() {
        let parsed = PresetManager.parseFileName("Geiss - Plasma Vortex")
        #expect(parsed.author == "Geiss")
        #expect(parsed.title == "Plasma Vortex")

        let noAuthor = PresetManager.parseFileName("SimplePreset")
        #expect(noAuthor.author == nil)
        #expect(noAuthor.title == "SimplePreset")

        let id1 = PresetManager.stablePresetId(relativePath: "Starter/A.milk", fileSize: 1234)
        let id2 = PresetManager.stablePresetId(relativePath: "Starter/A.milk", fileSize: 1234)
        let id3 = PresetManager.stablePresetId(relativePath: "Starter/A.milk", fileSize: 1235)
        #expect(id1.count == 16)
        #expect(id1 == id2)
        #expect(id1 != id3)
    }

    @Test func scanSearchFavoritesQuarantineAndPersistence() throws {
        let storeURL = tempStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL.deletingLastPathComponent()) }

        let manager = PresetManager(
            bundledFolder: Self.repoPresetsDir(),
            storeURL: storeURL,
            enableFileWatcher: false
        )
        let rescan = manager.rescan()
        #expect(rescan.totalCount >= 15)

        let tunnel = manager.list(query: "tunnel")
        #expect(!tunnel.isEmpty)
        let targetId = tunnel[0].id

        _ = manager.setFavorite(id: targetId, isFavorite: true)
        #expect(manager.list(favoritesOnly: true).contains { $0.id == targetId })
        #expect(manager.list(tag: "Favorite").contains { $0.id == targetId })

        let first = manager.next()
        #expect(first != nil)
        let second = manager.next()
        #expect(second != nil && second?.info.id != first?.info.id)
        let back = manager.previous()
        #expect(back?.info.id == first?.info.id)

        // Quarantine skips preset
        _ = manager.quarantine(pathOrId: targetId, reason: "shader error")
        let remaining = manager.list().filter { $0.id == targetId }
        #expect(remaining.first?.isQuarantined == true)

        for _ in 0..<(rescan.totalCount * 2) {
            let next = manager.next()
            #expect(next?.info.id != targetId)
        }

        // Persistence round-trip
        let reloaded = PresetManager(
            bundledFolder: Self.repoPresetsDir(),
            storeURL: storeURL,
            enableFileWatcher: false
        )
        _ = reloaded.rescan()
        let persisted = reloaded.list().first { $0.id == targetId }
        #expect(persisted?.isFavorite == true)
        #expect(persisted?.tags.contains(PresetManager.favoriteTag) == true)
        #expect(persisted?.isQuarantined == true)
        #expect(persisted?.quarantineReason == "shader error")
    }

    @Test func nextPreservesForwardHistoryAfterPrevious() throws {
        let storeURL = tempStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL.deletingLastPathComponent()) }

        let manager = PresetManager(
            bundledFolder: Self.repoPresetsDir(),
            storeURL: storeURL,
            enableFileWatcher: false
        )
        _ = manager.rescan()
        let all = manager.list()
        #expect(all.count >= 3)

        let a = all[0].id
        let b = all[1].id
        let c = all[2].id

        #expect(manager.select(id: a)?.info.id == a)
        #expect(manager.select(id: b)?.info.id == b)
        #expect(manager.select(id: c)?.info.id == c)
        #expect(manager.historyIndex == 2)

        #expect(manager.previous()?.info.id == b)
        #expect(manager.historyIndex == 1)
        #expect(manager.previous()?.info.id == a)
        #expect(manager.historyIndex == 0)

        #expect(manager.next()?.info.id == b)
        #expect(manager.historyIndex == 1)
        #expect(manager.next()?.info.id == c)
        #expect(manager.historyIndex == 2)
        #expect(!FileManager.default.fileExists(atPath: storeURL.path))
    }

    @Test func liveFileWatcherRescansWithoutDeadlocking() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-fsevents-test-\(UUID().uuidString)", isDirectory: true)
        let watchedDir = tempRoot.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
        let storeURL = tempRoot.appendingPathComponent("store.json")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let manager = PresetManager(
            bundledFolder: nil,
            storeURL: storeURL,
            enableFileWatcher: true
        )
        let updated = Mutex<Bool>(false)
        manager.onLibraryChanged = { items in
            if items.contains(where: { $0.fileName == "LiveAdded.milk" }) {
                updated.withLock { $0 = true }
            }
        }

        _ = try await manager.addUserFolder(watchedDir)
        let sampleMilk = try Data(contentsOf: Self.repoPresetsDir().appendingPathComponent("AcidScope - Neon Oscilloscope.milk"))
        try await Task.sleep(for: .milliseconds(250))
        try sampleMilk.write(to: watchedDir.appendingPathComponent("LiveAdded.milk"))

        let deadline = Date().addingTimeInterval(3.0)
        while !updated.withLock({ $0 }) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(updated.withLock { $0 }, "Expected live FSEvents rescan to discover LiveAdded.milk without deadlocking")
    }

    @Test func presetManagerRoutesScanningAndWatchingThroughAccessProvider() async throws {
        final class MockPresetFolderAccessProvider: PresetFolderAccessProvider, @unchecked Sendable {
            struct State: Sendable {
                var folders: [URL] = []
                var addCount = 0
                var removeCount = 0
                var withAccessSyncCount = 0
                var beginPersistentCount = 0
                var endPersistentCount = 0
            }
            let stateBox = Mutex<State>(State())

            func configuredFolders() async -> [URL] {
                currentFolders()
            }

            func currentFolders() -> [URL] {
                stateBox.withLock { $0.folders }
            }

            func addFolder(_ url: URL) async throws {
                let std = url.standardizedFileURL
                stateBox.withLock { state in
                    state.addCount += 1
                    if !state.folders.contains(std) {
                        state.folders.append(std)
                    }
                }
            }

            func removeFolder(_ url: URL) async throws {
                let std = url.standardizedFileURL
                stateBox.withLock { state in
                    state.removeCount += 1
                    state.folders.removeAll { $0 == std }
                }
            }

            func withAccess<T: Sendable>(to folder: URL, _ operation: @Sendable (URL) async throws -> T) async throws -> T {
                try await operation(folder)
            }

            func withAccessSync<T>(to folder: URL, _ operation: (URL) throws -> T) throws -> T {
                stateBox.withLock { $0.withAccessSyncCount += 1 }
                return try operation(folder)
            }

            func beginPersistentAccess(to folder: URL) -> URL? {
                stateBox.withLock { $0.beginPersistentCount += 1 }
                return folder
            }

            func endPersistentAccess(for folder: URL) {
                stateBox.withLock { $0.endPersistentCount += 1 }
            }
        }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-provider-test-\(UUID().uuidString)", isDirectory: true)
        let folder = tempRoot.appendingPathComponent("UserPack", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sampleMilk = try Data(contentsOf: Self.repoPresetsDir().appendingPathComponent("AcidScope - Neon Oscilloscope.milk"))
        try sampleMilk.write(to: folder.appendingPathComponent("Custom - ProviderTest.milk"))
        let storeURL = tempRoot.appendingPathComponent("store.json")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let mock = MockPresetFolderAccessProvider()
        do {
            let manager = PresetManager(
                bundledFolder: nil,
                storeURL: storeURL,
                accessProvider: mock,
                enableFileWatcher: true
            )
            _ = try await manager.addUserFolder(folder)
            #expect(manager.list().contains { $0.fileName == "Custom - ProviderTest.milk" })
            #expect(manager.userFolders == [folder.standardizedFileURL])

            let afterAdd = mock.stateBox.withLock { $0 }
            #expect(afterAdd.addCount == 1)
            #expect(afterAdd.withAccessSyncCount >= 1)
            #expect(afterAdd.beginPersistentCount == 1)
            #expect(afterAdd.endPersistentCount == 0)

            _ = try await manager.removeUserFolder(folder)
            #expect(manager.list().isEmpty)
            let afterRemove = mock.stateBox.withLock { $0 }
            #expect(afterRemove.removeCount == 1)
            #expect(afterRemove.endPersistentCount == 1)
        }
    }

    @Test func directProviderNormalizesAndDeduplicatesTrailingSlashURLs() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-dedup-test-\(UUID().uuidString)", isDirectory: true)
        let folder = tempRoot.appendingPathComponent("Pack", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let storeURL = tempRoot.appendingPathComponent("store.json")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let urlWithDir = URL(fileURLWithPath: folder.path + "/", isDirectory: true)
        let urlWithoutDir = URL(fileURLWithPath: folder.path, isDirectory: false)

        let provider = DirectPresetFolderAccessProvider(initialFolders: [urlWithDir, urlWithoutDir])
        #expect(provider.currentFolders().count == 1)
        #expect(provider.currentFolders().first?.path == folder.standardizedFileURL.path)

        try await provider.addFolder(urlWithoutDir)
        #expect(provider.currentFolders().count == 1)

        try await provider.removeFolder(urlWithoutDir)
        #expect(provider.currentFolders().isEmpty)

        // Custom provider returning duplicate URLs must not crash updateWatchedDirectories on rescan
        final class DuplicateProvider: PresetFolderAccessProvider, @unchecked Sendable {
            let urls: [URL]
            init(urls: [URL]) { self.urls = urls }
            func configuredFolders() async -> [URL] { urls }
            func currentFolders() -> [URL] { urls }
            func addFolder(_ url: URL) async throws {}
            func removeFolder(_ url: URL) async throws {}
            func withAccess<T: Sendable>(to folder: URL, _ operation: @Sendable (URL) async throws -> T) async throws -> T {
                try await operation(folder)
            }
            func withAccessSync<T>(to folder: URL, _ operation: (URL) throws -> T) throws -> T {
                try operation(folder)
            }
        }

        let dupManager = PresetManager(
            bundledFolder: nil,
            storeURL: storeURL,
            accessProvider: DuplicateProvider(urls: [urlWithDir, urlWithoutDir]),
            enableFileWatcher: true
        )
        _ = dupManager.rescan()
        #expect(dupManager.userFolderInfos().count == 1)
    }

    @Test func scansSymlinkedFolderAndPreservesSubfolderHierarchy() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-symlink-test-\(UUID().uuidString)", isDirectory: true)
        let realRoot = tempRoot.appendingPathComponent("RealPack", isDirectory: true)
        let subDir = realRoot.appendingPathComponent("Ambient/Deep", isDirectory: true)
        let linkURL = tempRoot.appendingPathComponent("LinkedPack", isDirectory: true)
        let storeURL = tempRoot.appendingPathComponent("store.json")
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sampleMilk = try Data(contentsOf: Self.repoPresetsDir().appendingPathComponent("AcidScope - Neon Oscilloscope.milk"))
        try sampleMilk.write(to: subDir.appendingPathComponent("Artist - Drift.milk"))
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: realRoot.path)

        let manager = PresetManager(
            bundledFolder: nil,
            storeURL: storeURL,
            enableFileWatcher: true
        )
        _ = try await manager.addUserFolder(linkURL)

        let all = manager.list()
        #expect(all.count == 1)
        #expect(all[0].folder == "LinkedPack/Ambient/Deep")
        #expect(manager.folders() == ["LinkedPack", "LinkedPack/Ambient", "LinkedPack/Ambient/Deep"])
        #expect(manager.list(folder: "LinkedPack").count == 1)
        #expect(manager.list(folder: "LinkedPack/Ambient").count == 1)
        #expect(manager.list(folder: "LinkedPack/Ambient/Deep").count == 1)
        #expect(manager.list(folder: "Linked").isEmpty)
    }

    @Test func disambiguatesCollidingFolderNamesWithoutSlash() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-collision-test-\(UUID().uuidString)", isDirectory: true)
        let bundledDir = tempRoot.appendingPathComponent("Bundled", isDirectory: true)
        let userStarter = tempRoot.appendingPathComponent("UserA/Starter", isDirectory: true)
        let packA = tempRoot.appendingPathComponent("CollectionA/Pack", isDirectory: true)
        let packB = tempRoot.appendingPathComponent("CollectionB/Pack", isDirectory: true)
        let storeURL = tempRoot.appendingPathComponent("store.json")
        for dir in [bundledDir, userStarter, packA, packB] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sampleMilk = try Data(contentsOf: Self.repoPresetsDir().appendingPathComponent("AcidScope - Neon Oscilloscope.milk"))
        try sampleMilk.write(to: bundledDir.appendingPathComponent("A - One.milk"))
        try sampleMilk.write(to: userStarter.appendingPathComponent("A - One.milk"))
        try sampleMilk.write(to: packA.appendingPathComponent("B - Two.milk"))
        try sampleMilk.write(to: packB.appendingPathComponent("B - Two.milk"))

        let manager = PresetManager(
            bundledFolder: bundledDir,
            storeURL: storeURL,
            enableFileWatcher: false
        )
        _ = try await manager.addUserFolder(userStarter)
        _ = try await manager.addUserFolder(packA)
        _ = try await manager.addUserFolder(packB)

        let all = manager.list()
        #expect(all.count == 4)
        #expect(Set(all.map(\.id)).count == 4)

        let rootFolders = manager.folderSummaries().filter { $0.depth == 0 }
        #expect(rootFolders.count == 4)
        #expect(Set(rootFolders.map(\.path)).count == 4)
        for root in rootFolders {
            #expect(!root.path.contains("/"))
            #expect(root.presetCount == 1)
        }
        #expect(rootFolders.contains { $0.path == "Starter" && !$0.isUserRoot })
        #expect(rootFolders.contains { $0.path == "Starter (UserA)" && $0.isUserRoot })
        #expect(rootFolders.contains { $0.path == "Pack" && $0.isUserRoot })
        #expect(rootFolders.contains { $0.path == "Pack (CollectionB)" && $0.isUserRoot })
    }

    @Test func containingFolderSummariesAndHierarchicalSubfolderFiltering() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-hierarchy-test-\(UUID().uuidString)", isDirectory: true)
        let megaPack = tempRoot.appendingPathComponent("MegaPack", isDirectory: true)
        let bass = megaPack.appendingPathComponent("Bass", isDirectory: true)
        let deep = megaPack.appendingPathComponent("Chill/Deep", isDirectory: true)
        let megaPack2 = tempRoot.appendingPathComponent("MegaPack-2", isDirectory: true)
        let emptyDir = tempRoot.appendingPathComponent("EmptyPack", isDirectory: true)
        let storeURL = tempRoot.appendingPathComponent("store.json")
        for dir in [bass, deep, megaPack2, emptyDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sampleMilk = try Data(contentsOf: Self.repoPresetsDir().appendingPathComponent("AcidScope - Neon Oscilloscope.milk"))
        try sampleMilk.write(to: bass.appendingPathComponent("Artist - Sub.milk"))
        try sampleMilk.write(to: deep.appendingPathComponent("Artist - Ocean.milk"))
        try sampleMilk.write(to: megaPack2.appendingPathComponent("Artist - Other.milk"))

        // Pre-populate store with trailing slashes to verify JSON cleanup on removal
        let seeded = PresetLibraryStoreData(
            userFolders: [megaPack.path + "/", megaPack2.path + "/", emptyDir.path + "/"]
        )
        PresetStore.save(seeded, to: storeURL)

        let manager = PresetManager(
            bundledFolder: nil,
            storeURL: storeURL,
            enableFileWatcher: false
        )
        _ = manager.rescan()

        #expect(manager.folders() == [
            "EmptyPack",
            "MegaPack",
            "MegaPack/Bass",
            "MegaPack/Chill",
            "MegaPack/Chill/Deep",
            "MegaPack-2"
        ])

        let summaries = manager.folderSummaries()
        let byPath = Dictionary(uniqueKeysWithValues: summaries.map { ($0.path, $0) })
        #expect(byPath["EmptyPack"]?.presetCount == 0)
        #expect(byPath["EmptyPack"]?.isUserRoot == true)
        #expect(byPath["MegaPack"]?.presetCount == 2)
        #expect(byPath["MegaPack"]?.depth == 0)
        #expect(byPath["MegaPack"]?.isUserRoot == true)
        #expect(byPath["MegaPack/Bass"]?.presetCount == 1)
        #expect(byPath["MegaPack/Bass"]?.depth == 1)
        #expect(byPath["MegaPack/Bass"]?.isUserRoot == false)
        #expect(byPath["MegaPack/Chill"]?.presetCount == 1)
        #expect(byPath["MegaPack/Chill"]?.depth == 1)
        #expect(byPath["MegaPack/Chill/Deep"]?.presetCount == 1)
        #expect(byPath["MegaPack/Chill/Deep"]?.depth == 2)
        #expect(byPath["MegaPack-2"]?.presetCount == 1)

        // Recursive filtering without prefix collisions
        #expect(manager.list(folder: "MegaPack").count == 2)
        #expect(manager.list(folder: "MegaPack/Chill").count == 1)
        #expect(manager.list(folder: "MegaPack/Chill/Deep").count == 1)
        #expect(manager.list(folder: "MegaPack-2").count == 1)
        #expect(manager.list(folder: "EmptyPack").isEmpty)

        // Remove using non-trailing-slash URL clears trailing-slash store entry
        _ = try await manager.removeUserFolder(URL(fileURLWithPath: megaPack.path, isDirectory: false))
        #expect(!manager.folders().contains("MegaPack"))
        #expect(manager.list(folder: "MegaPack-2").count == 1)
        let persisted = PresetStore.load(from: storeURL)
        #expect(!persisted.userFolders.contains { $0.contains("MegaPack/") || $0.hasSuffix("/MegaPack") })
        #expect(persisted.userFolders.count == 2)
    }

    @Test func searchTextAndSummaryHelpersStayInSyncAcrossMutations() throws {
        let storeURL = tempStoreURL()
        defer { try? FileManager.default.removeItem(at: storeURL.deletingLastPathComponent()) }

        let manager = PresetManager(
            bundledFolder: Self.repoPresetsDir(),
            storeURL: storeURL,
            enableFileWatcher: false
        )
        _ = manager.rescan()
        let all = manager.list()
        #expect(all.count >= 3)
        let p0 = all[0]
        let p1 = all[1]

        #expect(manager.preset(id: p0.id) == p0)
        #expect(manager.index(of: p0.id) == 0)
        #expect(manager.preset(id: "does-not-exist") == nil)
        #expect(manager.index(of: "does-not-exist") == nil)
        #expect(manager.favoritesCount == 0)

        let playlist = try #require(manager.createPlaylist(name: "Sync Test", presetIds: [p0.id, p1.id, "stale"]))
        #expect(manager.playlistPlayableCounts()[playlist.id] == 2)

        _ = manager.addTag("hyperspace", to: p0.id)
        #expect(manager.list(query: "hyperspace").map(\.id) == [p0.id])

        _ = manager.setFavorite(id: p0.id, isFavorite: true)
        #expect(manager.favoritesCount == 1)
        #expect(manager.list(query: "favorite").map(\.id) == [p0.id])

        _ = manager.renameTag(from: "hyperspace", to: "warpspeed")
        #expect(manager.list(query: "hyperspace").isEmpty)
        #expect(manager.list(query: "warpspeed").map(\.id) == [p0.id])

        _ = manager.removeTag("warpspeed", from: p0.id)
        #expect(manager.list(query: "warpspeed").isEmpty)

        _ = manager.setFavorite(id: p0.id, isFavorite: false)
        #expect(manager.favoritesCount == 0)
        #expect(manager.list(query: "favorite").isEmpty)

        _ = manager.addTag("tempdelete", to: p1.id)
        #expect(manager.list(query: "tempdelete").map(\.id) == [p1.id])
        _ = manager.deleteTag("tempdelete")
        #expect(manager.list(query: "tempdelete").isEmpty)

        _ = manager.quarantine(pathOrId: p1.id, reason: "bad shader")
        #expect(manager.playlistPlayableCounts()[playlist.id] == 1)

        let snapshot = manager.librarySnapshot()
        #expect(snapshot.presets.count == all.count)
        #expect(snapshot.favoritesCount == 0)
        #expect(snapshot.playlistPlayableCounts[playlist.id] == 1)
        #expect(snapshot.playlists.first?.id == playlist.id)
        #expect(snapshot.generation >= 1)
    }

    @Test func navigationWorksOnLargeSyntheticLibraryWithAndWithoutPlaylist() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-large-lib-\(UUID().uuidString)", isDirectory: true)
        let packDir = tempRoot.appendingPathComponent("LargePack", isDirectory: true)
        try FileManager.default.createDirectory(at: packDir, withIntermediateDirectories: true)
        let storeURL = tempRoot.appendingPathComponent("store.json")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sample = try Data(contentsOf: Self.repoPresetsDir().appendingPathComponent("AcidScope - Neon Oscilloscope.milk"))
        for i in 0..<1_000 {
            let name = String(format: "Author%02d - Preset %04d.milk", i % 10, i)
            try sample.write(to: packDir.appendingPathComponent(name))
        }

        let manager = PresetManager(
            bundledFolder: nil,
            storeURL: storeURL,
            accessProvider: DirectPresetFolderAccessProvider(initialFolders: [packDir]),
            enableFileWatcher: false
        )
        let rescan = manager.rescan()
        #expect(rescan.totalCount == 1_000)

        let all = manager.list()
        let first = all[0]
        let second = all[1]
        let third = all[2]
        let last = all[999]

        // Quarantine second preset to verify skipping without full-library set allocations
        _ = manager.quarantine(pathOrId: second.id, reason: "broken")

        #expect(manager.select(id: first.id)?.info.id == first.id)
        #expect(manager.next()?.info.id == third.id)
        #expect(manager.previous()?.info.id == first.id)
        #expect(manager.previous()?.info.id == last.id)

        // Fresh wrap check using a fresh manager instance
        let fresh = PresetManager(
            bundledFolder: nil,
            storeURL: storeURL,
            accessProvider: DirectPresetFolderAccessProvider(initialFolders: [packDir]),
            enableFileWatcher: false
        )
        _ = fresh.rescan()
        #expect(fresh.select(id: first.id)?.info.id == first.id)
        #expect(fresh.previous()?.info.id == last.id)
        #expect(fresh.next()?.info.id == first.id)

        // Shuffled next & random never pick quarantined preset or repeat current
        fresh.isShuffled = true
        var prevId = first.id
        for _ in 0..<25 {
            let pick = try #require(fresh.next())
            #expect(pick.info.id != second.id)
            #expect(pick.info.id != prevId)
            prevId = pick.info.id
        }
        for _ in 0..<25 {
            let pick = try #require(fresh.random())
            #expect(pick.info.id != second.id)
            #expect(pick.info.id != prevId)
            prevId = pick.info.id
        }

        // Playlist scoping skips quarantined items and stays inside playlist
        let pl = try #require(fresh.createPlaylist(name: "Small", presetIds: [first.id, second.id, third.id]))
        #expect(fresh.setActivePlaylist(id: pl.id))
        fresh.isShuffled = false
        #expect(fresh.select(id: first.id)?.info.id == first.id)
        #expect(fresh.next()?.info.id == third.id)
        #expect(fresh.next()?.info.id == first.id)
        for _ in 0..<10 {
            let pick = try #require(fresh.random())
            #expect(pick.info.id == first.id || pick.info.id == third.id)
        }
    }

    @Test func fileWatcherIgnoresNonMilkFilesAndTriggersOnMilkAdditions() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-fsevents-filter-\(UUID().uuidString)", isDirectory: true)
        let watchedDir = tempRoot.appendingPathComponent("Watched", isDirectory: true)
        try FileManager.default.createDirectory(at: watchedDir, withIntermediateDirectories: true)
        let storeURL = tempRoot.appendingPathComponent("store.json")
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let manager = PresetManager(
            bundledFolder: nil,
            storeURL: storeURL,
            enableFileWatcher: true
        )
        let callbackCount = Mutex<Int>(0)
        manager.onLibraryChanged = { _ in
            callbackCount.withLock { $0 += 1 }
        }

        _ = try await manager.addUserFolder(watchedDir)
        try await Task.sleep(for: .milliseconds(300))
        let baseline = callbackCount.withLock { $0 }

        try Data("ignore me".utf8).write(to: watchedDir.appendingPathComponent("readme.txt"))
        try Data([0, 1, 2]).write(to: watchedDir.appendingPathComponent(".DS_Store"))
        try await Task.sleep(for: .milliseconds(900))
        #expect(callbackCount.withLock { $0 } == baseline, "Expected non-.milk files not to trigger rescan")

        let sampleMilk = try Data(contentsOf: Self.repoPresetsDir().appendingPathComponent("AcidScope - Neon Oscilloscope.milk"))
        try sampleMilk.write(to: watchedDir.appendingPathComponent("Added.milk"))

        let deadline = Date().addingTimeInterval(3.0)
        while callbackCount.withLock({ $0 }) <= baseline && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(callbackCount.withLock { $0 } > baseline, "Expected .milk addition to trigger rescan")
    }
}
