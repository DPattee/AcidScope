import AcidScopeProtocol
import AcidScopeRender
import Foundation
import Testing
@testable import AcidScopeControl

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
                meshWidth: 96,
                meshHeight: 72
            )
        }
        controller1.updateAudioSettings(AudioSettings(gainDb: 5.5, agcEnabled: false, isMuted: true))
        controller1.setRenderResolutionPreset(.qhd1440)
        controller1.aspectScalingMode = .aspectFit
        controller1.setHUDMode(.always)
        controller1.setTargetFPS(120)

        let controller2 = AcidScopeAppController(userDefaults: defaults)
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
        #expect(controller2.playback.meshWidth == 96)
        #expect(controller2.playback.meshHeight == 72)
        #expect(controller2.presetManager.isShuffled == true)
        #expect(controller2.audioSettings == AudioSettings(gainDb: 5.5, agcEnabled: false, isMuted: true))
        #expect(controller2.renderResolutionPreset == .qhd1440)
        #expect(controller2.aspectScalingMode == .aspectFit)
        #expect(controller2.localVideo.hudMode == .always)
        #expect(controller2.localVideo.fps == 120)
    }
}
