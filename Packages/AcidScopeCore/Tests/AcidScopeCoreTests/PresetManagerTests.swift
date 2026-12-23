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
}
