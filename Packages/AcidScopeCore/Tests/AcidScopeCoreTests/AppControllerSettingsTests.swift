import AcidScopePresets
import AcidScopeProtocol
import Foundation
import Testing
@testable import AcidScopeControl
@testable import AcidScopeRender

@MainActor
struct AppControllerSettingsTests {
    @Test func settingsPersistAndRestoreAcrossInstances() {
        let suiteName = "com.acidscope.tests.settings.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller1 = AcidScopeAppController(userDefaults: defaults)
        controller1.themeMode = .outrun
        controller1.appearanceMode = .light
        controller1.updatePlayback { _ in
            PlaybackState(
                isPaused: true,
                isPresetLocked: true,
                isShuffled: true,
                presetDurationSec: 45.0,
                softCutDurationSec: 4.5,
                beatSensitivity: 1.8,
                hardCutEnabled: true,
                hardCutSensitivity: 3.2,
                hardCutDurationSec: 15.0,
                meshWidth: 96,
                meshHeight: 72
            )
        }
        controller1.updateAudioSettings(AudioSettings(gainDb: 5.5, agcEnabled: false, isMuted: true, bassSensitivity: 1.6, midSensitivity: 0.8, trebleSensitivity: 2.2))
        controller1.setRenderResolutionPreset(.qhd1440)
        controller1.aspectScalingMode = .aspectFit
        controller1.setHUDMode(.always)
        controller1.setHUDDuration(7.5)
        controller1.setTargetFPS(120)
        controller1.updateNDIVideo { _ in
            NDIVideoState(
                enabled: true,
                streamName: "Studio Visualizer",
                groups: "Public,Stage",
                width: 2560,
                height: 1440,
                fps: 59.94,
                pixelFormat: .bgra,
                includeAudio: true,
                hudBurnIn: true,
                pauseWhenNoReceivers: false,
                receiverCount: 3
            )
        }
        defer { controller1.shutdown() }

        let controller2 = AcidScopeAppController(userDefaults: defaults)
        defer { controller2.shutdown() }
        #expect(controller2.themeMode == .outrun)
        #expect(controller2.appearanceMode == .light)
        // isPaused resets to false on launch so visualizer does not boot frozen
        #expect(controller2.playback.isPaused == false)
        #expect(controller2.playback.isPresetLocked == true)
        #expect(controller2.playback.isShuffled == true)
        #expect(controller2.playback.presetDurationSec == 45.0)
        #expect(controller2.playback.softCutDurationSec == 4.5)
        #expect(controller2.playback.beatSensitivity == 1.8)
        #expect(controller2.playback.hardCutEnabled == true)
        #expect(controller2.playback.hardCutSensitivity == 3.2)
        #expect(controller2.playback.hardCutDurationSec == 15.0)
        #expect(controller2.playback.meshWidth == 96)
        #expect(controller2.playback.meshHeight == 72)
        #expect(controller2.presetManager.isShuffled == true)
        #expect(controller2.audioSettings == AudioSettings(gainDb: 5.5, agcEnabled: false, isMuted: true, bassSensitivity: 1.6, midSensitivity: 0.8, trebleSensitivity: 2.2))
        controller2.toggleMute()
        #expect(controller2.audioSettings.isMuted == false)
        #expect(controller2.audioSettings.bassSensitivity == 1.6)
        #expect(controller2.audioSettings.midSensitivity == 0.8)
        #expect(controller2.audioSettings.trebleSensitivity == 2.2)
        #expect(controller2.renderResolutionPreset == .qhd1440)
        #expect(controller2.aspectScalingMode == .aspectFit)
        #expect(controller2.localVideo.hudMode == .always)
        #expect(controller2.hudDurationSec == 7.5)
        #expect(controller2.localVideo.fps == 120)
        #expect(controller2.ndiVideo.enabled == true)
        #expect(controller2.ndiVideo.streamName == "Studio Visualizer")
        #expect(controller2.ndiVideo.groups == "Public,Stage")
        #expect(controller2.ndiVideo.width == 2560)
        #expect(controller2.ndiVideo.height == 1440)
        #expect(controller2.ndiVideo.fps == 59.94)
        #expect(controller2.ndiVideo.pixelFormat == .bgra)
        #expect(controller2.ndiVideo.includeAudio == true)
        #expect(controller2.ndiVideo.hudBurnIn == true)
        #expect(controller2.ndiVideo.pauseWhenNoReceivers == false)
        // receiverCount always resets to 0 on restore
        #expect(controller2.ndiVideo.receiverCount == 0)
    }

    @Test func legacyPersistedAppSettingsDecodeWithDefaultHUDSettings() throws {
        let legacyJSON = """
        {
          "playback": {
            "isPaused": false,
            "isPresetLocked": false,
            "isShuffled": false,
            "presetDurationSec": 30.0,
            "softCutDurationSec": 3.0,
            "beatSensitivity": 1.0,
            "hardCutEnabled": false,
            "meshWidth": 48,
            "meshHeight": 36
          },
          "audioSettings": {
            "gainDb": 0.0,
            "agcEnabled": true,
            "isMuted": false
          },
          "audioChannelOffset": 0,
          "renderResolutionPreset": "auto",
          "aspectScalingMode": "aspectFill",
          "localDisplayMode": "windowed",
          "hudMode": "auto",
          "targetFPS": 60
        }
        """
        let decoded = try JSONDecoder().decode(PersistedAppSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.hudDurationSec == 4.0)
        #expect(decoded.audioSettings.bassSensitivity == 1.0)
        #expect(decoded.audioSettings.midSensitivity == 1.0)
        #expect(decoded.audioSettings.trebleSensitivity == 1.0)
        #expect(decoded.ndiDiscoveryGroups == nil)
        #expect(decoded.ndiDiscoveryExtraIPs == nil)
        #expect(decoded.ndiVideo == NDIVideoState())
        #expect(decoded.remoteControl.enabled == true)
        #expect(decoded.remoteControl.port == AcidScopeBonjourConstants.defaultPort)
        #expect(decoded.remoteControl.localhostOnly == false)
    }

    @Test func remoteControlSettingsPersistAcrossInstances() {
        let suiteName = "com.acidscope.tests.remote.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller1 = AcidScopeAppController(userDefaults: defaults, autoStartControlServer: false)
        defer { controller1.shutdown() }
        let custom = RemoteControlSettings(
            enabled: false,
            port: 9123,
            localhostOnly: true,
            bonjourEnabled: false,
            serverName: "Booth Mac"
        )
        controller1.updateRemoteControlSettings(custom, restartIfNeeded: false)

        let controller2 = AcidScopeAppController(userDefaults: defaults, autoStartControlServer: false)
        defer { controller2.shutdown() }
        #expect(controller2.remoteControlSettings == custom)
        #expect(controller2.serverId == controller1.serverId)
    }

    @Test func ndiDiscoverySettingsPersistNormalizeAndPreservePermissionStatus() {
        let suiteName = "com.acidscope.tests.ndidiscovery.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller1 = AcidScopeAppController(userDefaults: defaults)
        defer { controller1.shutdown() }

        controller1.updateNDIDiscovery(groups: "  stage, monitor  ", extraIPs: "  192.168.1.40  ")
        #expect(controller1.ndiDiscoveryGroups == "stage, monitor")
        #expect(controller1.ndiDiscoveryExtraIPs == "192.168.1.40")

        // Verify selecting an NDI audio source does not overwrite TCC audioPermissionStatus
        controller1.audioPermissionStatus = .deniedOrSilent
        controller1.selectNDIAudioSource(name: "NonExistent-TCC-Test-Feed", channelOffset: 0)
        #expect(controller1.audioPermissionStatus == .deniedOrSilent)
        controller1.audioEngine.stopAll()

        let controller2 = AcidScopeAppController(userDefaults: defaults)
        defer { controller2.shutdown() }
        #expect(controller2.ndiDiscoveryGroups == "stage, monitor")
        #expect(controller2.ndiDiscoveryExtraIPs == "192.168.1.40")

        controller2.updateNDIDiscovery(groups: "   ", extraIPs: "")
        #expect(controller2.ndiDiscoveryGroups == nil)
        #expect(controller2.ndiDiscoveryExtraIPs == nil)

        let controller3 = AcidScopeAppController(userDefaults: defaults)
        defer { controller3.shutdown() }
        #expect(controller3.ndiDiscoveryGroups == nil)
        #expect(controller3.ndiDiscoveryExtraIPs == nil)
    }

    @Test func setVisualizerOpenReappliesPersistedDisplayMode() {
        let suiteName = "com.acidscope.tests.vizmode.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let expectedDisplayId = "test-display-uuid-42"
        let controller1 = AcidScopeAppController(userDefaults: defaults)
        controller1.setDisplayMode(.borderlessFullscreen, displayId: expectedDisplayId)

        let controller2 = AcidScopeAppController(userDefaults: defaults)
        var toggleCalls: [Bool] = []
        var applyCalls: [(LocalDisplayMode, String?)] = []
        controller2.onToggleVisualizerWindow = { toggleCalls.append($0) }
        controller2.onApplyVisualizerMode = { mode, displayId in
            applyCalls.append((mode, displayId))
        }

        controller2.setVisualizerOpen(true)
        #expect(toggleCalls == [true])
        #expect(applyCalls.count == 1)
        #expect(applyCalls.first?.0 == .borderlessFullscreen)
        #expect(applyCalls.first?.1 == expectedDisplayId)

        controller2.setVisualizerOpen(false)
        #expect(toggleCalls == [true, false])
        #expect(applyCalls.count == 1)
        #expect(controller2.localVideo.mode == .borderlessFullscreen)
    }

    @Test func recordLocalDisplayModeUpdatesAndPersistsWithoutReapplying() {
        let suiteName = "com.acidscope.tests.recordmode.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller1 = AcidScopeAppController(userDefaults: defaults)
        controller1.setDisplayMode(.borderlessFullscreen, displayId: "display-1")

        var applyCalled = false
        controller1.onApplyVisualizerMode = { _, _ in
            applyCalled = true
        }

        controller1.recordLocalDisplayMode(.windowed)
        #expect(applyCalled == false)
        #expect(controller1.localVideo.mode == .windowed)

        let controller2 = AcidScopeAppController(userDefaults: defaults)
        #expect(controller2.localVideo.mode == .windowed)
    }

    @Test func isRenderIdleTracksControlPreviewAndVisualizerVisibility() {
        let suiteName = "com.acidscope.tests.idle.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = AcidScopeAppController(userDefaults: defaults)
        #expect(controller.isRenderIdle == true)

        controller.setControlPreviewVisible(true)
        #expect(controller.isRenderIdle == false)

        controller.setVisualizerVisible(true)
        #expect(controller.isRenderIdle == false)

        controller.setControlPreviewVisible(false)
        #expect(controller.isRenderIdle == false)

        controller.setVisualizerVisible(false)
        #expect(controller.isRenderIdle == true)

        // With windows closed, NDI enabled + pauseWhenNoReceivers=true & 0 RX stays idle.
        controller.ndiVideo = NDIVideoState(enabled: true, pauseWhenNoReceivers: true, receiverCount: 0)
        #expect(controller.isRenderIdle == true)

        // When a receiver connects, render loop wakes even with all windows closed.
        controller.ndiVideo = NDIVideoState(enabled: true, pauseWhenNoReceivers: true, receiverCount: 1)
        #expect(controller.isRenderIdle == false)

        // With pauseWhenNoReceivers=false, render loop stays active even with 0 receivers.
        controller.ndiVideo = NDIVideoState(enabled: true, pauseWhenNoReceivers: false, receiverCount: 0)
        #expect(controller.isRenderIdle == false)
    }

    @Test func controllerManagesPlaylistsAndTagsWithIsolatedStore() throws {
        let suiteName = "com.acidscope.tests.playlists.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-ctrl-playlist-\(UUID().uuidString)", isDirectory: true)
        let presetsDir = tempRoot.appendingPathComponent("Presets", isDirectory: true)
        let storeURL = tempRoot.appendingPathComponent("preset-library.json")
        try FileManager.default.createDirectory(at: presetsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repoPresets = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ThirdParty/Presets", isDirectory: true)
        let sample = try Data(contentsOf: repoPresets.appendingPathComponent("AcidScope - Neon Oscilloscope.milk"))
        try sample.write(to: presetsDir.appendingPathComponent("Alpha - One.milk"))
        try sample.write(to: presetsDir.appendingPathComponent("Beta - Two.milk"))

        let controller = AcidScopeAppController(userDefaults: defaults, presetStoreURL: storeURL)
        // Load temporary presets directly through presetManager with Direct access provider
        let loaded = PresetManager(
            bundledFolder: presetsDir,
            storeURL: storeURL,
            enableFileWatcher: false
        )
        _ = loaded.rescan()
        let ids = loaded.list().map(\.id)
        #expect(ids.count == 2)

        // Create, rename, reorder, activate, and delete playlists through controller
        let created = try #require(controller.createPlaylist(name: "Warmup", presetIds: ids))
        #expect(controller.playlists.count == 1)
        let initialRev = controller.libraryRevision

        controller.renamePlaylist(id: created.id, name: "Main Set")
        #expect(controller.playlists.first?.name == "Main Set")
        #expect(controller.libraryRevision > initialRev)

        controller.movePresets(inPlaylist: created.id, fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(controller.playlists.first?.presetIds == [ids[1], ids[0]])

        controller.activatePlaylist(id: created.id, loadIfNeeded: false)
        #expect(controller.activePlaylistId == created.id)
        #expect(controller.activePlaylist?.name == "Main Set")

        controller.deletePlaylist(id: created.id)
        #expect(controller.playlists.isEmpty)
        #expect(controller.activePlaylistId == nil)
    }

    @Test func shouldUseDisplaySyncDisengagesWhenNDIFPSExceedsLocalFPS() {
        let suiteName = "com.acidscope.tests.displaysync.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = AcidScopeAppController(userDefaults: defaults)
        defer { controller.shutdown() }

        #expect(controller.shouldUseDisplaySync == false)
        controller.setVisualizerVisible(true)
        controller.setTargetFPS(30)
        #expect(controller.shouldUseDisplaySync == true)

        // Enabling NDI at 60 fps while local display runs at 30 fps must disengage display sync
        controller.updateNDIVideo { current in
            NDIVideoState(
                enabled: true,
                streamName: current.streamName,
                groups: current.groups,
                width: 1280,
                height: 720,
                fps: 60.0,
                pixelFormat: current.pixelFormat,
                includeAudio: current.includeAudio,
                hudBurnIn: current.hudBurnIn,
                pauseWhenNoReceivers: false,
                receiverCount: 0
            )
        }
        #expect(controller.shouldUseDisplaySync == false)

        // Raising local FPS to match NDI re-enables display sync
        controller.setTargetFPS(60)
        #expect(controller.shouldUseDisplaySync == true)

        // Dropping local FPS back to 30 and disabling NDI keeps display sync enabled
        controller.setTargetFPS(30)
        #expect(controller.shouldUseDisplaySync == false)
        controller.setNDIVideoEnabled(false)
        #expect(controller.shouldUseDisplaySync == true)
    }

    @Test func ndiMatchCanvasResolutionPersistsAndSyncs() {
        let suiteName = "com.acidscope.tests.matchcanvas.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller1 = AcidScopeAppController(userDefaults: defaults)
        defer { controller1.shutdown() }

        #expect(controller1.ndiMatchCanvasResolution == false)
        controller1.setNDIMatchCanvasResolution(true)
        #expect(controller1.ndiMatchCanvasResolution == true)
        #expect(controller1.ndiVideo.width == (controller1.renderWidth & ~1))
        #expect(controller1.ndiVideo.height == (controller1.renderHeight & ~1))

        controller1.setRenderResolutionPreset(.qhd1440)
        #expect(controller1.ndiVideo.width == 2560)
        #expect(controller1.ndiVideo.height == 1440)

        let controller2 = AcidScopeAppController(userDefaults: defaults)
        defer { controller2.shutdown() }
        #expect(controller2.ndiMatchCanvasResolution == true)
        #expect(controller2.ndiVideo.width == 2560)
        #expect(controller2.ndiVideo.height == 1440)

        controller2.setNDIMatchCanvasResolution(false)
        #expect(controller2.ndiMatchCanvasResolution == false)
    }

    @Test func hudBurnInSyncsOnMuteUpdateAudioSettingsAndInputDeviceSelect() {
        let suiteName = "com.acidscope.tests.hudsync.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = AcidScopeAppController(userDefaults: defaults)
        defer { controller.shutdown() }

        controller.setHUDMode(.always)
        controller.updateNDIVideo { current in
            NDIVideoState(
                enabled: false,
                streamName: current.streamName,
                groups: current.groups,
                width: current.width,
                height: current.height,
                fps: current.fps,
                pixelFormat: current.pixelFormat,
                includeAudio: current.includeAudio,
                hudBurnIn: true,
                pauseWhenNoReceivers: current.pauseWhenNoReceivers,
                receiverCount: 0
            )
        }

        let toastBeforeMute = controller.presetToastID
        controller.updateAudioSettings(AudioSettings(gainDb: 0.0, agcEnabled: true, isMuted: true))
        #expect(controller.presetToastID == toastBeforeMute + 1)
        #expect(controller.ndiVideoSink?.currentHUDState?.isMuted == true)

        // Non-mute audio update must not re-pulse HUD toast
        controller.updateAudioSettings(AudioSettings(gainDb: 6.0, agcEnabled: true, isMuted: true))
        #expect(controller.presetToastID == toastBeforeMute + 1)
        #expect(controller.ndiVideoSink?.currentHUDState?.isMuted == true)

        controller.updateAudioSettings(AudioSettings(gainDb: 6.0, agcEnabled: true, isMuted: false))
        #expect(controller.presetToastID == toastBeforeMute + 2)
        #expect(controller.ndiVideoSink?.currentHUDState?.isMuted == false)

        controller.refreshAudioDevices()
        if let firstDevice = controller.audioDevices.first {
            let toastBeforeInput = controller.presetToastID
            controller.selectInputDevice(uid: firstDevice.uid, channelOffset: 0)
            if controller.lastError == nil {
                #expect(controller.presetToastID == toastBeforeInput + 1)
                #expect(controller.ndiVideoSink?.currentHUDState?.audioSourceName == controller.activeAudioSource.displayName)
            }
        }
    }

    @Test func shouldUseDisplaySyncRespectsPhysicalScreenMaxFPSAndNonHarmonicRates() {
        let suiteName = "com.acidscope.tests.displaysynchz.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = AcidScopeAppController(userDefaults: defaults)
        defer { controller.shutdown() }

        controller.setVisualizerOpen(true)
        controller.setVisualizerVisible(true)
        controller.setTargetFPS(60)

        func setNDIFPS(_ fps: Double) {
            controller.updateNDIVideo { current in
                NDIVideoState(
                    enabled: true,
                    streamName: current.streamName,
                    groups: current.groups,
                    width: 1280,
                    height: 720,
                    fps: fps,
                    pixelFormat: current.pixelFormat,
                    includeAudio: current.includeAudio,
                    hudBurnIn: current.hudBurnIn,
                    pauseWhenNoReceivers: false,
                    receiverCount: 0
                )
            }
        }

        // Physical 30 Hz TV with local=60 and ndi=60 must disengage display sync and pace at 60 fps
        setNDIFPS(60.0)
        controller.setVisualizerScreenMaxFPS(30)
        #expect(controller.shouldUseDisplaySync == false)
        #expect(controller.effectiveTargetFPS() == 60.0)

        // Physical 50 Hz display with ndi=60 must disengage display sync and pace at 60 fps
        controller.setVisualizerScreenMaxFPS(50)
        #expect(controller.shouldUseDisplaySync == false)
        #expect(controller.effectiveTargetFPS() == 60.0)

        // 60 Hz display with 59.94 NDI must disengage display sync and pace at 59.94 fps
        controller.setVisualizerScreenMaxFPS(60)
        setNDIFPS(59.94)
        #expect(controller.shouldUseDisplaySync == false)
        #expect(abs(controller.effectiveTargetFPS() - 59.94) < 0.01)

        // 120 Hz display with local=120 and 59.94 NDI must disengage display sync and pace at 119.88 fps
        controller.setTargetFPS(120)
        controller.setVisualizerScreenMaxFPS(120)
        #expect(controller.shouldUseDisplaySync == false)
        #expect(abs(controller.effectiveTargetFPS() - 119.88) < 0.01)

        // Exact harmonic ratios keep display sync enabled
        controller.setTargetFPS(60)
        controller.setVisualizerScreenMaxFPS(60)
        setNDIFPS(30.0)
        #expect(controller.shouldUseDisplaySync == true)
        #expect(controller.effectiveTargetFPS() == 60.0)

        controller.setTargetFPS(120)
        controller.setVisualizerScreenMaxFPS(120)
        setNDIFPS(60.0)
        #expect(controller.shouldUseDisplaySync == true)
        #expect(controller.effectiveTargetFPS() == 120.0)
    }

    @Test func controllerSyncsFolderSummariesAndUserFolderInfosOnAddAndRemove() async throws {
        let suiteName = "com.acidscope.tests.folders.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-ctrl-folders-\(UUID().uuidString)", isDirectory: true)
        let packDir = tempRoot.appendingPathComponent("CustomPack", isDirectory: true)
        let nestedDir = packDir.appendingPathComponent("Bass", isDirectory: true)
        let storeURL = tempRoot.appendingPathComponent("preset-library.json")
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repoPresets = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ThirdParty/Presets", isDirectory: true)
        let sample = try Data(contentsOf: repoPresets.appendingPathComponent("AcidScope - Neon Oscilloscope.milk"))
        try sample.write(to: nestedDir.appendingPathComponent("Artist - Wobble.milk"))

        let controller = AcidScopeAppController(userDefaults: defaults, presetStoreURL: storeURL, autoStartControlServer: false)
        defer { controller.shutdown() }

        _ = try await controller.presetManager.addUserFolder(packDir)
        controller.rescanPresets()

        #expect(controller.folders == ["CustomPack", "CustomPack/Bass"])
        #expect(controller.folderSummaries.count == 2)
        #expect(controller.folderSummaries.first?.path == "CustomPack")
        #expect(controller.folderSummaries.first?.presetCount == 1)
        #expect(controller.folderSummaries.first?.isUserRoot == true)
        #expect(controller.userPresetFolderInfos.count == 1)
        #expect(controller.userPresetFolderInfos.first?.label == "CustomPack")
        #expect(controller.userPresetFolderInfos.first?.presetCount == 1)
        #expect(controller.userPresetFolderInfos.first?.exists == true)

        _ = try await controller.presetManager.removeUserFolder(packDir)
        controller.rescanPresets()

        #expect(controller.folders.isEmpty)
        #expect(controller.folderSummaries.isEmpty)
        #expect(controller.userPresetFolderInfos.isEmpty)
    }

    @Test func presetSwitchingDoesNotBumpLibraryRevisionAndMutationsUpdateCounts() async throws {
        let suiteName = "com.acidscope.tests.presetsync.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            Issue.record("Failed to create isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-ctrl-sync-\(UUID().uuidString)", isDirectory: true)
        let presetsDir = tempRoot.appendingPathComponent("Presets", isDirectory: true)
        let storeURL = tempRoot.appendingPathComponent("preset-library.json")
        try FileManager.default.createDirectory(at: presetsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let repoPresets = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ThirdParty/Presets", isDirectory: true)
        let sample = try Data(contentsOf: repoPresets.appendingPathComponent("AcidScope - Neon Oscilloscope.milk"))
        try sample.write(to: presetsDir.appendingPathComponent("Alpha - One.milk"))
        try sample.write(to: presetsDir.appendingPathComponent("Beta - Two.milk"))
        try sample.write(to: presetsDir.appendingPathComponent("Gamma - Three.milk"))

        let controller = AcidScopeAppController(
            userDefaults: defaults,
            presetStoreURL: storeURL,
            autoStartControlServer: false
        )
        defer { controller.shutdown() }

        _ = try await controller.presetManager.addUserFolder(presetsDir)
        controller.rescanPresets()

        #expect(controller.presetCount == 3)
        #expect(controller.presets.count == 3)
        #expect(controller.favoritesCount == 0)

        let p0 = controller.presets[0]
        let p1 = controller.presets[1]
        let revBeforeSwitch = controller.libraryRevision

        controller.selectPreset(id: p0.id)
        #expect(controller.currentPreset?.id == p0.id)
        #expect(controller.libraryRevision == revBeforeSwitch)

        controller.nextPreset()
        #expect(controller.currentPreset?.id == p1.id)
        #expect(controller.libraryRevision == revBeforeSwitch)

        controller.previousPreset()
        #expect(controller.currentPreset?.id == p0.id)
        #expect(controller.libraryRevision == revBeforeSwitch)

        controller.randomPreset()
        #expect(controller.currentPreset != nil)
        #expect(controller.libraryRevision == revBeforeSwitch)

        // Single-preset mutations bump libraryRevision and update cached counts/tags in place
        let revBeforeFav = controller.libraryRevision
        controller.toggleFavorite(id: p0.id)
        #expect(controller.libraryRevision == revBeforeFav + 1)
        #expect(controller.favoritesCount == 1)
        #expect(controller.presets[0].isFavorite == true)
        #expect(controller.availableTags.contains { $0.tag == PresetManager.favoriteTag && $0.count == 1 })

        let revBeforeTag = controller.libraryRevision
        controller.addTag("ambient", to: p1.id)
        #expect(controller.libraryRevision == revBeforeTag + 1)
        #expect(controller.presets[1].tags.contains("ambient"))
        #expect(controller.availableTags.contains { $0.tag == "ambient" && $0.count == 1 })

        controller.removeTag("ambient", from: p1.id)
        #expect(!controller.presets[1].tags.contains("ambient"))
        #expect(!controller.availableTags.contains { $0.tag == "ambient" })

        // Playlist counts update on quarantine/unquarantine
        let pl = try #require(controller.createPlaylist(name: "Live", presetIds: [p0.id, p1.id]))
        #expect(controller.playlistPlayableCounts[pl.id] == 2)
        _ = controller.presetManager.quarantine(pathOrId: p1.id, reason: "compile error")
        controller.unquarantinePreset(id: p1.id)
        #expect(controller.playlistPlayableCounts[pl.id] == 2)
        #expect(controller.presets[1].isQuarantined == false)

        // Async rescan picks up newly added file
        try sample.write(to: presetsDir.appendingPathComponent("Delta - Four.milk"))
        controller.rescanPresetsAsync()
        let deadline = Date().addingTimeInterval(3.0)
        while controller.presetCount < 4 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(controller.presetCount == 4)
        #expect(controller.presets.count == 4)
        #expect(controller.isRescanningPresets == false)
    }
}
