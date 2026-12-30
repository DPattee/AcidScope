import Foundation
import Testing
@testable import AcidScopeProtocol

struct WidgetSharedModelsTests {
    private let encoder = AcidScopeJSONCodec.makeEncoder()
    private let decoder = AcidScopeJSONCodec.makeDecoder()

    @Test func appGroupCandidatesOrderAndFiltering() {
        let candidates = AcidScopeAppGroupConstants.appGroupCandidates(
            entitlementGroups: [
                "$(TeamIdentifierPrefix)com.acidscope.shared",
                "TEAM123456.com.acidscope.shared",
                "TEAM123456.com.acidscope.shared",
                "  "
            ],
            teamIdentifierPrefix: "TEAM123456."
        )
        #expect(candidates == [
            "TEAM123456.com.acidscope.shared",
            "group.com.acidscope.shared"
        ])

        let fromPrefix = AcidScopeAppGroupConstants.appGroupCandidates(
            entitlementGroups: [],
            teamIdentifierPrefix: "ABCD1234"
        )
        #expect(fromPrefix == [
            "ABCD1234.com.acidscope.shared",
            "group.com.acidscope.shared"
        ])

        let fallbackOnly = AcidScopeAppGroupConstants.appGroupCandidates(
            entitlementGroups: ["$(TeamIdentifierPrefix)com.acidscope.shared"],
            teamIdentifierPrefix: "$(TeamIdentifierPrefix)"
        )
        #expect(fallbackOnly == [
            "group.com.acidscope.shared"
        ])
    }

    @Test func widgetSharedStateRoundTripAndBackwardCompatibility() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let favorites = (1...6).map { idx in
            WidgetFavoritePreset(id: "fav-\(idx)", slug: "preset-\(idx)", title: "Preset \(idx)", author: "Author \(idx)")
        }
        let state = WidgetSharedState(
            schemaVersion: 1,
            stateRevision: 42,
            updatedAt: now,
            isRunning: true,
            hostPID: 12345,
            hostBundleIdentifier: "com.acidscope.mac",
            serverName: "Studio Mac",
            apiEnabled: true,
            apiPort: 8765,
            themeMode: "outrun",
            appearanceMode: "dark",
            currentPresetId: "fav-1",
            currentPresetTitle: "Preset 1",
            currentPresetAuthor: "Author 1",
            isCurrentPresetFavorite: true,
            activePlaylistName: "Club Set",
            isPaused: false,
            isPresetLocked: true,
            isShuffled: true,
            audioSourceName: "System Audio",
            audioSourceType: .systemTap,
            isAudioMuted: true,
            isAudioSilent: false,
            isLocalVisualizerEnabled: true,
            isNDIEnabled: true,
            ndiStreamName: "AcidScope Live",
            ndiReceiverCount: 3,
            ndiPauseWhenNoReceivers: false,
            favoritePresets: favorites,
            hasThumbnail: true,
            thumbnailUpdatedAt: now
        )

        #expect(state.favoritePresets.count == 4)
        let data = try encoder.encode(state)
        let decoded = try decoder.decode(WidgetSharedState.self, from: data)
        #expect(decoded == state)

        // Minimal legacy payload defaults gracefully
        let minimalJSON = Data("{}".utf8)
        let minimal = try decoder.decode(WidgetSharedState.self, from: minimalJSON)
        #expect(minimal.schemaVersion == 1)
        #expect(minimal.isRunning == false)
        #expect(minimal.hostBundleIdentifier == AcidScopeAppGroupConstants.defaultHostBundleIdentifier)
        #expect(minimal.favoritePresets.isEmpty)
    }

    @Test func widgetAuthAndCommandRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_735_000_000)
        let auth = WidgetAuthConfig(token: "secret-token", port: 9123, updatedAt: now)
        let authData = try encoder.encode(auth)
        #expect(try decoder.decode(WidgetAuthConfig.self, from: authData) == auth)

        let command = WidgetCommand(
            id: "cmd-1",
            createdAt: now,
            action: .selectPreset,
            presetId: "neon-oscilloscope",
            boolValue: nil,
            transition: .hard
        )
        let cmdData = try encoder.encode(command)
        #expect(try decoder.decode(WidgetCommand.self, from: cmdData) == command)
    }

    @Test func storageAtomicWriteReadAndCommandDrain() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-widget-storage-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let storage = WidgetAppGroupStorage(containerURL: tempDir)
        let state = WidgetSharedState.placeholder
        try storage.writeState(state)
        #expect(storage.readState() == state)

        let auth = WidgetAuthConfig(token: "tok-123", port: 8765, updatedAt: Date(timeIntervalSince1970: 1_735_000_000))
        try storage.writeAuth(auth)
        #expect(storage.readAuth() == auth)

        let jpegStub = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        try storage.writeThumbnail(jpegStub)
        #expect(try Data(contentsOf: storage.thumbnailURL) == jpegStub)

        let baseTime = Date(timeIntervalSince1970: 1_735_000_100)
        let cmdOld = WidgetCommand(id: "old", createdAt: baseTime.addingTimeInterval(-120), action: .previousPreset)
        let cmdFirst = WidgetCommand(id: "first", createdAt: baseTime.addingTimeInterval(-2), action: .nextPreset)
        let cmdSecond = WidgetCommand(id: "second", createdAt: baseTime.addingTimeInterval(-1), action: .toggleLock)

        try storage.enqueueCommand(cmdSecond)
        try storage.enqueueCommand(cmdFirst)
        try storage.enqueueCommand(cmdOld)

        // Write a corrupt file and a hidden temp file
        let corruptURL = storage.commandsDirectoryURL.appendingPathComponent("cmd-0000000000001-bad.json")
        try Data("{not valid".utf8).write(to: corruptURL)
        let hiddenTempURL = storage.commandsDirectoryURL.appendingPathComponent(".cmd-inflight.tmp")
        try Data("partial".utf8).write(to: hiddenTempURL)

        let drained = storage.drainCommands(maxAge: 30, now: baseTime)
        #expect(drained == [cmdFirst, cmdSecond])
        #expect(!FileManager.default.fileExists(atPath: corruptURL.path))
        // Hidden temp file should be left alone
        #expect(FileManager.default.fileExists(atPath: hiddenTempURL.path))
        // Draining again returns empty
        #expect(storage.drainCommands(maxAge: 30, now: baseTime).isEmpty)

        #if !os(Windows)
        // Permissions check on state & auth files
        let stateAttrs = try FileManager.default.attributesOfItem(atPath: storage.stateURL.path)
        #expect((stateAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let authAttrs = try FileManager.default.attributesOfItem(atPath: storage.authURL.path)
        #expect((authAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #endif
    }

    @Test func writeFileAtomicallyConcurrentWritesLeaveNoTempFilesAndPreserve0600() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-widget-concurrent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let targetURL = tempDir.appendingPathComponent("widget-state.json")

        // Run concurrent writes starting from a non-existent destination and continuing through overwrites.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for idx in 0..<24 {
                group.addTask {
                    let payload = Data("{\"idx\":\(idx)}".utf8)
                    try WidgetAppGroupStorage.writeFileAtomically(data: payload, to: targetURL, permissions: 0o600)
                }
            }
            try await group.waitForAll()
        }

        #if !os(Windows)
        let attrs = try FileManager.default.attributesOfItem(atPath: targetURL.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #endif

        let entries = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        #expect(entries == ["widget-state.json"])

        let finalData = try Data(contentsOf: targetURL)
        let decoded = try JSONSerialization.jsonObject(with: finalData) as? [String: Int]
        #expect(decoded?["idx"] != nil)
    }

    @Test func writeFileAtomicallyCleansUpTempFileOnFailure() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-widget-cleanup-\(UUID().uuidString)", isDirectory: true)
        let blockingDir = tempDir.appendingPathComponent("target", isDirectory: true)
        try FileManager.default.createDirectory(at: blockingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var threwError = false
        do {
            try WidgetAppGroupStorage.writeFileAtomically(data: Data("payload".utf8), to: blockingDir, permissions: 0o600)
        } catch {
            threwError = true
        }
        #expect(threwError)

        let entries = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        #expect(entries == ["target"])
    }

    @Test func ndiStandbyRespectsPauseWhenNoReceivers() {
        let disabledPause = WidgetSharedState(
            isNDIEnabled: false,
            ndiReceiverCount: 0,
            ndiPauseWhenNoReceivers: true
        )
        #expect(disabledPause.isNDIStandby == false)

        let enabledNoPauseZeroRX = WidgetSharedState(
            isNDIEnabled: true,
            ndiReceiverCount: 0,
            ndiPauseWhenNoReceivers: false
        )
        #expect(enabledNoPauseZeroRX.isNDIStandby == false)

        let enabledPauseZeroRX = WidgetSharedState(
            isNDIEnabled: true,
            ndiReceiverCount: 0,
            ndiPauseWhenNoReceivers: true
        )
        #expect(enabledPauseZeroRX.isNDIStandby == true)

        let enabledPauseOneRX = WidgetSharedState(
            isNDIEnabled: true,
            ndiReceiverCount: 1,
            ndiPauseWhenNoReceivers: true
        )
        #expect(enabledPauseOneRX.isNDIStandby == false)

        let enabledNoPauseOneRX = WidgetSharedState(
            isNDIEnabled: true,
            ndiReceiverCount: 1,
            ndiPauseWhenNoReceivers: false
        )
        #expect(enabledNoPauseOneRX.isNDIStandby == false)
    }
}
