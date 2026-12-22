import AcidScopeControl
import AcidScopeProtocol
import AcidScopeRender
import SwiftUI

struct OutputsPanelView: View {
    @Bindable var controller: AcidScopeAppController
    @Environment(\.colorScheme) private var systemColorScheme

    var body: some View {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox("Local Display Visualizer") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Button(controller.isVisualizerOpen ? "Close Visualizer Window" : "Open Visualizer Window") {
                                controller.setVisualizerOpen(!controller.isVisualizerOpen)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.accent)
                            .foregroundStyle(palette.accentForeground)

                            Button("Windowed") {
                                controller.setDisplayMode(.windowed)
                            }
                            Button("Fullscreen") {
                                controller.setDisplayMode(.fullscreen)
                            }
                            Button("Borderless Fullscreen") {
                                controller.setDisplayMode(.borderlessFullscreen)
                            }
                        }
                        .controlSize(.small)

                        HStack(spacing: 16) {
                            Picker("Target Display", selection: Binding(
                                get: { controller.localVideo.displayId ?? "" },
                                set: { newId in
                                    controller.setDisplayMode(controller.localVideo.mode, displayId: newId)
                                }
                            )) {
                                ForEach(controller.displays) { display in
                                    Text("\(display.name) (\(display.width)×\(display.height))\(display.isMain ? " ★" : "")")
                                        .tag(display.displayId)
                                }
                            }
                            .frame(maxWidth: 320)

                            Picker("Scaling", selection: $controller.aspectScalingMode) {
                                ForEach(AspectScalingMode.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .frame(width: 150)
                        }
                        .font(.caption)

                        HStack(spacing: 16) {
                            Picker("Resolution", selection: Binding(
                                get: { controller.renderResolutionPreset },
                                set: { controller.setRenderResolutionPreset($0) }
                            )) {
                                ForEach(RenderResolutionPreset.allCases) { preset in
                                    Text(preset.label).tag(preset)
                                }
                            }
                            .frame(width: 240)

                            Text("Active: \(controller.renderWidth)×\(controller.renderHeight)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.secondaryText)
                        }
                        .font(.caption)

                        HStack(spacing: 16) {
                            Picker("Target FPS", selection: Binding(
                                get: { controller.localVideo.fps },
                                set: { controller.setTargetFPS($0) }
                            )) {
                                Text("30 FPS").tag(30)
                                Text("60 FPS").tag(60)
                                Text("120 FPS").tag(120)
                            }
                            .frame(width: 160)

                            Picker("HUD Overlay", selection: Binding(
                                get: { controller.localVideo.hudMode },
                                set: { controller.setHUDMode($0) }
                            )) {
                                Text("Auto (\(Int(controller.hudDurationSec.rounded()))s)").tag(HUDMode.auto)
                                Text("Always On").tag(HUDMode.always)
                                Text("Off").tag(HUDMode.off)
                            }
                            .frame(width: 180)
                        }
                        .font(.caption)

                        HStack(spacing: 16) {
                            sliderRow(
                                label: "HUD Auto-Hide",
                                value: controller.hudDurationSec,
                                range: 1.0...15.0,
                                unit: "s",
                                palette: palette
                            ) { val in
                                controller.setHUDDuration(val)
                            }
                            .disabled(controller.localVideo.hudMode != .auto)
                            .opacity(controller.localVideo.hudMode == .auto ? 1.0 : 0.5)

                            Toggle("HUD Scanlines", isOn: Binding(
                                get: { controller.hudScanlinesEnabled },
                                set: { controller.setHUDScanlinesEnabled($0) }
                            ))
                            .font(.caption)
                        }
                    }
                    .padding(6)
                }

                GroupBox("Engine Tuning") {
                    VStack(alignment: .leading, spacing: 10) {
                        sliderRow(
                            label: "Preset Duration",
                            value: controller.playback.presetDurationSec,
                            range: 5...120,
                            unit: "s",
                            palette: palette
                        ) { val in
                            controller.updatePlayback { p in
                                PlaybackState(
                                    isPaused: p.isPaused, isPresetLocked: p.isPresetLocked, isShuffled: p.isShuffled,
                                    presetDurationSec: val, softCutDurationSec: p.softCutDurationSec,
                                    beatSensitivity: p.beatSensitivity, hardCutEnabled: p.hardCutEnabled,
                                    hardCutSensitivity: p.hardCutSensitivity, hardCutDurationSec: p.hardCutDurationSec,
                                    meshWidth: p.meshWidth, meshHeight: p.meshHeight
                                )
                            }
                        }

                        sliderRow(
                            label: "Soft Cut Duration",
                            value: controller.playback.softCutDurationSec,
                            range: 0.5...10,
                            unit: "s",
                            palette: palette
                        ) { val in
                            controller.updatePlayback { p in
                                PlaybackState(
                                    isPaused: p.isPaused, isPresetLocked: p.isPresetLocked, isShuffled: p.isShuffled,
                                    presetDurationSec: p.presetDurationSec, softCutDurationSec: val,
                                    beatSensitivity: p.beatSensitivity, hardCutEnabled: p.hardCutEnabled,
                                    hardCutSensitivity: p.hardCutSensitivity, hardCutDurationSec: p.hardCutDurationSec,
                                    meshWidth: p.meshWidth, meshHeight: p.meshHeight
                                )
                            }
                        }

                        sliderRow(
                            label: "Beat Sensitivity",
                            value: controller.playback.beatSensitivity,
                            range: 0.2...3.0,
                            unit: "×",
                            palette: palette
                        ) { val in
                            controller.updatePlayback { p in
                                PlaybackState(
                                    isPaused: p.isPaused, isPresetLocked: p.isPresetLocked, isShuffled: p.isShuffled,
                                    presetDurationSec: p.presetDurationSec, softCutDurationSec: p.softCutDurationSec,
                                    beatSensitivity: val, hardCutEnabled: p.hardCutEnabled,
                                    hardCutSensitivity: p.hardCutSensitivity, hardCutDurationSec: p.hardCutDurationSec,
                                    meshWidth: p.meshWidth, meshHeight: p.meshHeight
                                )
                            }
                        }

                        HStack(spacing: 16) {
                            Toggle("Beat-Driven Hard Cuts", isOn: Binding(
                                get: { controller.playback.hardCutEnabled },
                                set: { val in
                                    controller.updatePlayback { p in
                                        PlaybackState(
                                            isPaused: p.isPaused, isPresetLocked: p.isPresetLocked, isShuffled: p.isShuffled,
                                            presetDurationSec: p.presetDurationSec, softCutDurationSec: p.softCutDurationSec,
                                            beatSensitivity: p.beatSensitivity, hardCutEnabled: val,
                                            hardCutSensitivity: p.hardCutSensitivity, hardCutDurationSec: p.hardCutDurationSec,
                                            meshWidth: p.meshWidth, meshHeight: p.meshHeight
                                        )
                                    }
                                }
                            ))

                            Picker("Mesh Quality", selection: Binding(
                                get: { controller.playback.meshWidth },
                                set: { w in
                                    let h = (w * 3) / 4
                                    controller.updatePlayback { p in
                                        PlaybackState(
                                            isPaused: p.isPaused, isPresetLocked: p.isPresetLocked, isShuffled: p.isShuffled,
                                            presetDurationSec: p.presetDurationSec, softCutDurationSec: p.softCutDurationSec,
                                            beatSensitivity: p.beatSensitivity, hardCutEnabled: p.hardCutEnabled,
                                            hardCutSensitivity: p.hardCutSensitivity, hardCutDurationSec: p.hardCutDurationSec,
                                            meshWidth: w, meshHeight: h
                                        )
                                    }
                                }
                            )) {
                                Text("32×24").tag(32)
                                Text("48×36").tag(48)
                                Text("64×48").tag(64)
                                Text("96×72").tag(96)
                                Text("128×96").tag(128)
                            }
                            .frame(width: 170)
                        }
                        .font(.caption)

                        sliderRow(
                            label: "Hard Cut Sensitivity",
                            value: controller.playback.hardCutSensitivity,
                            range: 0.5...5.0,
                            unit: "×",
                            palette: palette
                        ) { val in
                            controller.updatePlayback { p in
                                PlaybackState(
                                    isPaused: p.isPaused, isPresetLocked: p.isPresetLocked, isShuffled: p.isShuffled,
                                    presetDurationSec: p.presetDurationSec, softCutDurationSec: p.softCutDurationSec,
                                    beatSensitivity: p.beatSensitivity, hardCutEnabled: p.hardCutEnabled,
                                    hardCutSensitivity: val, hardCutDurationSec: p.hardCutDurationSec,
                                    meshWidth: p.meshWidth, meshHeight: p.meshHeight
                                )
                            }
                        }
                        .disabled(!controller.playback.hardCutEnabled)
                        .opacity(controller.playback.hardCutEnabled ? 1.0 : 0.5)

                        sliderRow(
                            label: "Hard Cut Min Delay",
                            value: controller.playback.hardCutDurationSec,
                            range: 5.0...120.0,
                            unit: "s",
                            palette: palette
                        ) { val in
                            controller.updatePlayback { p in
                                PlaybackState(
                                    isPaused: p.isPaused, isPresetLocked: p.isPresetLocked, isShuffled: p.isShuffled,
                                    presetDurationSec: p.presetDurationSec, softCutDurationSec: p.softCutDurationSec,
                                    beatSensitivity: p.beatSensitivity, hardCutEnabled: p.hardCutEnabled,
                                    hardCutSensitivity: p.hardCutSensitivity, hardCutDurationSec: val,
                                    meshWidth: p.meshWidth, meshHeight: p.meshHeight
                                )
                            }
                        }
                        .disabled(!controller.playback.hardCutEnabled)
                        .opacity(controller.playback.hardCutEnabled ? 1.0 : 0.5)
                    }
                    .padding(6)
                }

                GroupBox("Keyboard Shortcuts (Visualizer Window)") {
                    Text("Space: Lock · ←/→: Prev/Next · R: Random · F: Borderless Fullscreen · H: Cycle HUD · L: Favorite · M: Mute · P: Pause · Esc: Exit Fullscreen")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .padding(4)
                }
            }
            .padding(14)
        }
        .groupBoxStyle(AcidScopeGroupBoxStyle(palette: palette))
        .tint(palette.accent)
    }

    private func sliderRow(
        label: String,
        value: Double,
        range: ClosedRange<Double>,
        unit: String,
        palette: AcidScopePalette,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(palette.primaryText)
                .frame(width: 120, alignment: .leading)
            Slider(value: Binding(get: { value }, set: onChange), in: range)
            Text(String(format: "%.1f%@", value, unit))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.primaryText)
                .frame(width: 56, alignment: .trailing)
        }
    }
}
