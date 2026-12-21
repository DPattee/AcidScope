import Foundation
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
        #expect(persisted?.isQuarantined == true)
        #expect(persisted?.quarantineReason == "shader error")
    }
}
