import AcidScopeProtocol
import Foundation
import Synchronization
import Testing
@testable import AcidScopeControl

private final class RecordingWidgetReloader: WidgetTimelineReloader, @unchecked Sendable {
    private let countBox = Mutex<Int>(0)

    var reloadCount: Int {
        countBox.withLock { $0 }
    }

    func reloadAllTimelines() {
        countBox.withLock { $0 += 1 }
    }
}

struct AppGroupBridgeTests {
    @Test func stateWritesImmediatelyAndReloadsAreThrottled() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-appgroup-throttle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let reloader = RecordingWidgetReloader()
        let bridge = AppGroupBridge(
            containerURL: tempDir,
            reloader: reloader,
            reloadMinInterval: 0.25
        )
        let storage = WidgetAppGroupStorage(containerURL: tempDir)

        // Rapid burst of 4 publishes: disk must always reflect the latest state immediately,
        // while timeline reloads coalesce to 1 leading + 1 trailing.
        for idx in 1...4 {
            let state = WidgetSharedState(
                isRunning: true,
                currentPresetId: "p-\(idx)",
                currentPresetTitle: "Preset \(idx)"
            )
            let published = bridge.publishState(state)
            #expect(published.stateRevision == UInt64(idx))
            let onDisk = storage.readState()
            #expect(onDisk?.currentPresetId == "p-\(idx)")
            #expect(onDisk?.stateRevision == UInt64(idx))
        }

        // Only the leading reload should have fired so far.
        #expect(reloader.reloadCount == 1)

        // Wait for the coalesced trailing reload.
        try await Task.sleep(for: .milliseconds(360))
        #expect(reloader.reloadCount == 2)

        // A publish immediately after the trailing reload should schedule a new trailing reload;
        // markHostStopped must bypass the throttle, cancel pending reload, and write isRunning == false.
        bridge.publishState(WidgetSharedState(isRunning: true, currentPresetId: "p-5", currentPresetTitle: "Preset 5"))
        #expect(reloader.reloadCount == 2)

        bridge.markHostStopped(state: WidgetSharedState(isRunning: true, currentPresetId: "p-5", currentPresetTitle: "Preset 5"))
        #expect(reloader.reloadCount == 3)
        let stoppedState = storage.readState()
        #expect(stoppedState?.isRunning == false)
        #expect(stoppedState?.stateRevision == 6)

        // Confirm canceled trailing reload does not fire again.
        try await Task.sleep(for: .milliseconds(320))
        #expect(reloader.reloadCount == 3)
    }

    @Test func thumbnailWriteUpdatesStateMetadata() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-appgroup-thumb-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let reloader = RecordingWidgetReloader()
        let bridge = AppGroupBridge(
            containerURL: tempDir,
            reloader: reloader,
            reloadMinInterval: 0.0
        )
        let storage = WidgetAppGroupStorage(containerURL: tempDir)

        bridge.publishState(WidgetSharedState(isRunning: true, currentPresetId: "p-1", currentPresetTitle: "Initial"))
        let thumbBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46])
        let thumbDate = Date(timeIntervalSince1970: 1_735_000_200)
        bridge.publishThumbnail(thumbBytes, updatedAt: thumbDate)

        #expect(try Data(contentsOf: storage.thumbnailURL) == thumbBytes)
        let afterThumb = storage.readState()
        #expect(afterThumb?.hasThumbnail == true)
        #expect(afterThumb?.thumbnailUpdatedAt == thumbDate)

        // Subsequent state publishes must preserve thumbnail metadata automatically.
        bridge.publishState(WidgetSharedState(isRunning: true, currentPresetId: "p-2", currentPresetTitle: "Next"))
        let afterNext = storage.readState()
        #expect(afterNext?.hasThumbnail == true)
        #expect(afterNext?.thumbnailUpdatedAt == thumbDate)
    }

    @MainActor
    @Test func commandFileFallbackExecutesOnControllerAndUpdatesWidgetState() async throws {
        let suiteName = "com.acidscope.tests.widgetcmd.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw NSError(domain: "Test", code: 1)
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-widget-cmd-\(UUID().uuidString)", isDirectory: true)
        let presetsDir = tempDir.appendingPathComponent("Presets", isDirectory: true)
        let storeURL = tempDir.appendingPathComponent("preset-library.json")
        let authURL = tempDir.appendingPathComponent("paired-clients.json")
        let tokenURL = tempDir.appendingPathComponent("local.token")
        let appGroupDir = tempDir.appendingPathComponent("appgroup", isDirectory: true)
        try FileManager.default.createDirectory(at: presetsDir, withIntermediateDirectories: true)

        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let milk = "author=AcidScope\nfps=60\n[preset00]\n"
        try milk.write(to: presetsDir.appendingPathComponent("One - Alpha.milk"), atomically: true, encoding: .utf8)
        try milk.write(to: presetsDir.appendingPathComponent("Two - Beta.milk"), atomically: true, encoding: .utf8)
        try milk.write(to: presetsDir.appendingPathComponent("Three - Gamma.milk"), atomically: true, encoding: .utf8)

        let reloader = RecordingWidgetReloader()
        let tokenStore = FileLocalAuthTokenStore(localTokenURL: tokenURL, appGroupDirectory: appGroupDir)
        let controller = AcidScopeAppController(
            userDefaults: defaults,
            presetStoreURL: storeURL,
            autoStartControlServer: false,
            authStorageURL: authURL,
            tokenStore: tokenStore,
            appGroupDirectory: appGroupDir,
            widgetTimelineReloader: reloader,
            widgetReloadMinInterval: 0.05
        )
        defer { controller.shutdown() }

        var rcSettings = controller.remoteControlSettings
        rcSettings.enabled = false
        controller.updateRemoteControlSettings(rcSettings, restartIfNeeded: false)

        _ = try await controller.presetManager.addUserFolder(presetsDir)
        controller.rescanPresets()
        controller.startWidgetCommandWatcher()

        let storage = WidgetAppGroupStorage(containerURL: appGroupDir)
        let firstPreset = controller.presets[0]
        let thirdPreset = controller.presets[2]

        func waitUntil(timeoutMs: Int = 300, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(10))
            }
            return condition()
        }

        // 1. nextPreset
        let nextFile = try storage.enqueueCommand(WidgetCommand(action: .nextPreset))
        let nextOK = await waitUntil {
            controller.currentPreset?.id == firstPreset.id
                && storage.readState()?.currentPresetId == firstPreset.id
                && !FileManager.default.fileExists(atPath: nextFile.path)
        }
        #expect(nextOK)

        // 2. toggleLock
        let lockFile = try storage.enqueueCommand(WidgetCommand(action: .toggleLock))
        let lockOK = await waitUntil {
            controller.playback.isPresetLocked
                && storage.readState()?.isPresetLocked == true
                && !FileManager.default.fileExists(atPath: lockFile.path)
        }
        #expect(lockOK)

        // 3. toggleNDI
        let ndiFile = try storage.enqueueCommand(WidgetCommand(action: .toggleNDI))
        let ndiOK = await waitUntil {
            controller.ndiVideo.enabled
                && storage.readState()?.isNDIEnabled == true
                && !FileManager.default.fileExists(atPath: ndiFile.path)
        }
        #expect(ndiOK)

        // 4. toggleMute
        let muteFile = try storage.enqueueCommand(WidgetCommand(action: .toggleMute))
        let muteOK = await waitUntil {
            controller.audioSettings.isMuted
                && storage.readState()?.isAudioMuted == true
                && !FileManager.default.fileExists(atPath: muteFile.path)
        }
        #expect(muteOK)

        // 5. selectPreset
        let selectFile = try storage.enqueueCommand(WidgetCommand(action: .selectPreset, presetId: thirdPreset.id, transition: .hard))
        let selectOK = await waitUntil {
            controller.currentPreset?.id == thirdPreset.id
                && storage.readState()?.currentPresetId == thirdPreset.id
                && !FileManager.default.fileExists(atPath: selectFile.path)
        }
        #expect(selectOK)
    }

    @MainActor
    @Test func controlAPIMutationsSyncWidgetStateAndFavoritesWithinBudget() async throws {
        let suiteName = "com.acidscope.tests.widgetapi.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw NSError(domain: "Test", code: 1)
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-widget-api-\(UUID().uuidString)", isDirectory: true)
        let presetsDir = tempDir.appendingPathComponent("Presets", isDirectory: true)
        let storeURL = tempDir.appendingPathComponent("preset-library.json")
        let authURL = tempDir.appendingPathComponent("paired-clients.json")
        let tokenURL = tempDir.appendingPathComponent("local.token")
        let appGroupDir = tempDir.appendingPathComponent("appgroup", isDirectory: true)
        try FileManager.default.createDirectory(at: presetsDir, withIntermediateDirectories: true)

        let milk = "author=AcidScope\nfps=60\n[preset00]\n"
        for i in 1...5 {
            try milk.write(to: presetsDir.appendingPathComponent("Pack - Preset 0\(i).milk"), atomically: true, encoding: .utf8)
        }

        let reloader = RecordingWidgetReloader()
        let tokenStore = FileLocalAuthTokenStore(localTokenURL: tokenURL, appGroupDirectory: appGroupDir)
        let controller = AcidScopeAppController(
            userDefaults: defaults,
            presetStoreURL: storeURL,
            autoStartControlServer: false,
            authStorageURL: authURL,
            tokenStore: tokenStore,
            appGroupDirectory: appGroupDir,
            widgetTimelineReloader: reloader,
            widgetReloadMinInterval: 0.05
        )

        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        var rcSettings = controller.remoteControlSettings
        rcSettings.enabled = true
        rcSettings.localhostOnly = true
        rcSettings.bonjourEnabled = false
        rcSettings.serverName = "Widget Test Mac"
        controller.updateRemoteControlSettings(rcSettings, restartIfNeeded: false)

        _ = try await controller.presetManager.addUserFolder(presetsDir)
        controller.rescanPresets()

        // Star all 5 presets and confirm widget state caps favorites at 4.
        for preset in controller.presets {
            controller.toggleFavorite(id: preset.id)
        }

        let storage = WidgetAppGroupStorage(containerURL: appGroupDir)
        #expect(storage.readState()?.favoritePresets.count == 4)

        guard let port = await controller.startControlServerAsync(overridePort: 0),
              let token = await tokenStore.currentToken() else {
            throw NSError(domain: "Test", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to start server"])
        }

        let client = AcidScopeAPIClient(baseURL: URL(string: "http://127.0.0.1:\(port)")!, bearerToken: token)

        let startedState = storage.readState()
        #expect(startedState?.apiEnabled == true)
        #expect(startedState?.apiPort == port)

        // Check each REST mutation stays within 300ms and updates widget-state.json immediately.
        let t1 = ProcessInfo.processInfo.systemUptime
        let afterNext = try await client.nextPreset()
        #expect((ProcessInfo.processInfo.systemUptime - t1) < 0.30)
        #expect(storage.readState()?.currentPresetId == afterNext.currentPreset?.id)

        let t2 = ProcessInfo.processInfo.systemUptime
        _ = try await client.patchPlayback(PlaybackPatchRequest(isPresetLocked: true))
        #expect((ProcessInfo.processInfo.systemUptime - t2) < 0.30)
        #expect(storage.readState()?.isPresetLocked == true)

        let t3 = ProcessInfo.processInfo.systemUptime
        _ = try await client.startVisualizer(VisualizerLifecycleRequest(ndi: true))
        #expect((ProcessInfo.processInfo.systemUptime - t3) < 0.30)
        #expect(storage.readState()?.isNDIEnabled == true)

        let t4 = ProcessInfo.processInfo.systemUptime
        _ = try await client.stopVisualizer(VisualizerLifecycleRequest(ndi: true))
        #expect((ProcessInfo.processInfo.systemUptime - t4) < 0.30)
        #expect(storage.readState()?.isNDIEnabled == false)

        let t5 = ProcessInfo.processInfo.systemUptime
        _ = try await client.setAudioMuted(AudioMuteRequest(isMuted: true))
        #expect((ProcessInfo.processInfo.systemUptime - t5) < 0.30)
        #expect(storage.readState()?.isAudioMuted == true)

        let targetPreset = controller.presets[3]
        let t6 = ProcessInfo.processInfo.systemUptime
        _ = try await client.selectPreset(PresetSelectRequest(presetId: targetPreset.id, transition: .hard))
        #expect((ProcessInfo.processInfo.systemUptime - t6) < 0.30)
        #expect(storage.readState()?.currentPresetId == targetPreset.id)

        // Confirm shutdown writes isRunning == false synchronously.
        controller.shutdown()
        #expect(storage.readState()?.isRunning == false)
    }
}
