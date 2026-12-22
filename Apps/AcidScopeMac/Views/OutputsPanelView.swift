import AcidScopeControl
import AcidScopeProtocol
import AcidScopeRender
import SwiftUI

enum OutputTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case localDisplay = "Local Display"
    case ndiOutput = "NDI Output"

    var id: String { rawValue }
    var title: String { rawValue }
}

struct OutputsPanelView: View {
    @Bindable var controller: AcidScopeAppController
    @Binding var selectedOutputTab: OutputTab?
    @Binding var isEngineTuningExpanded: Bool
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var streamNameDraft: String = ""
    @State private var groupsDraft: String = ""

    private var effectiveSelectedTab: OutputTab {
        if let selectedOutputTab {
            return selectedOutputTab
        }
        if !controller.isVisualizerOpen && controller.ndiVideo.enabled {
            return .ndiOutput
        }
        return .localDisplay
    }

    private func isOptionEnabled(_ tab: OutputTab) -> Bool {
        switch tab {
        case .localDisplay:
            return controller.isVisualizerOpen
        case .ndiOutput:
            return controller.ndiVideo.enabled
        }
    }

    private var ndiStatusBadge: (label: String, color: Color) {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )
        if !controller.ndiVideo.enabled {
            return ("OFF", palette.secondaryText)
        }
        if controller.ndiVideo.pauseWhenNoReceivers && controller.ndiVideo.receiverCount == 0 {
            return ("STANDBY", palette.warning)
        }
        return ("STREAMING", palette.accent)
    }

    private func applyNDIIdentityDrafts() {
        let name = streamNameDraft
        let groups = groupsDraft
        controller.updateNDIVideo { current in
            NDIVideoState(
                enabled: current.enabled,
                streamName: name,
                groups: groups.isEmpty ? nil : groups,
                width: current.width,
                height: current.height,
                fps: current.fps,
                pixelFormat: current.pixelFormat,
                includeAudio: current.includeAudio,
                hudBurnIn: current.hudBurnIn,
                pauseWhenNoReceivers: current.pauseWhenNoReceivers,
                receiverCount: current.receiverCount
            )
        }
        streamNameDraft = controller.ndiVideo.streamName
        groupsDraft = controller.ndiVideo.groups ?? ""
    }

    private var ndiResolutionBinding: Binding<String> {
        Binding(
            get: {
                if controller.ndiMatchCanvasResolution {
                    return "matchCanvas"
                }
                return "\(controller.ndiVideo.width)x\(controller.ndiVideo.height)"
            },
            set: { raw in
                if raw == "matchCanvas" {
                    controller.setNDIMatchCanvasResolution(true)
                    return
                }
                let parts = raw.split(separator: "x").compactMap { Int($0) }
                guard parts.count == 2 else { return }
                controller.setNDIMatchCanvasResolution(false)
                controller.updateNDIVideo { c in
                    NDIVideoState(
                        enabled: c.enabled, streamName: c.streamName, groups: c.groups,
                        width: parts[0], height: parts[1], fps: c.fps,
                        pixelFormat: c.pixelFormat, includeAudio: c.includeAudio,
                        hudBurnIn: c.hudBurnIn, pauseWhenNoReceivers: c.pauseWhenNoReceivers,
                        receiverCount: c.receiverCount
                    )
                }
            }
        )
    }

    private static let ndiStandardResolutions = ["1280x720", "1920x1080", "2560x1440", "3840x2160"]

    var body: some View {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    outputTabBar(palette: palette)

                    switch effectiveSelectedTab {
                    case .localDisplay:
                        localDisplaySection(palette: palette)
                    case .ndiOutput:
                        ndiOutputSection(palette: palette)
                    }
                }

                AcidScopeCollapsibleGroupBox(
                    title: "Engine Tuning",
                    isExpanded: $isEngineTuningExpanded,
                    palette: palette
                ) {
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
                    Text("Space: Lock · ←/→: Prev/Next · R: Random · F: Borderless Fullscreen · H: Cycle HUD · L: Favorite · M: Mute · P: Pause · N: Toggle NDI · Esc: Exit Fullscreen")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .padding(4)
                }
            }
            .padding(14)
        }
        .groupBoxStyle(AcidScopeGroupBoxStyle(palette: palette))
        .tint(palette.accent)
        .onAppear {
            streamNameDraft = controller.ndiVideo.streamName
            groupsDraft = controller.ndiVideo.groups ?? ""
        }
        .onChange(of: controller.ndiVideo.streamName) { _, newValue in
            if streamNameDraft != newValue {
                streamNameDraft = newValue
            }
        }
        .onChange(of: controller.ndiVideo.groups) { _, newValue in
            let normalized = newValue ?? ""
            if groupsDraft != normalized {
                groupsDraft = normalized
            }
        }
    }

    private func outputTabBar(palette: AcidScopePalette) -> some View {
        HStack(spacing: 4) {
            ForEach(OutputTab.allCases) { tab in
                let isSelected = effectiveSelectedTab == tab
                let isEnabled = isOptionEnabled(tab)
                Button {
                    selectedOutputTab = tab
                } label: {
                    HStack(spacing: 5) {
                        Text(tab.title)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        if isEnabled {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.accent)
                                .accessibilityLabel("Enabled")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .foregroundStyle(isSelected ? palette.accent : palette.primaryText)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(isSelected ? palette.accent.opacity(0.18) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(isSelected ? palette.accent.opacity(0.45) : Color.clear, lineWidth: 1)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(4)
        .background(palette.panelSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(palette.bezel, lineWidth: 1)
        )
    }

    private func localDisplaySection(palette: AcidScopePalette) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button(controller.isVisualizerOpen ? "Hide Visualizer" : "Show Visualizer") {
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
            }
            .padding(6)
        } label: {
            Label("Local Display", systemImage: "display")
        }
    }

    private func ndiOutputSection(palette: AcidScopePalette) -> some View {
        let badge = ndiStatusBadge
        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Toggle("Enable NDI", isOn: Binding(
                        get: { controller.ndiVideo.enabled },
                        set: { controller.setNDIVideoEnabled($0) }
                    ))
                    .font(.caption.weight(.semibold))

                    Text(badge.label)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(badge.color.opacity(0.18))
                        .foregroundStyle(badge.color)
                        .clipShape(RoundedRectangle(cornerRadius: 3))

                    if controller.ndiVideo.enabled {
                        Text("\(controller.ndiVideo.receiverCount) RX")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(palette.controlFill)
                            .foregroundStyle(palette.primaryText)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }

                    Spacer()

                    Text(String(format: "~%.0f Mbps", controller.ndiEstimatedBandwidthMbps))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                }

                if let activeName = controller.ndiActiveSourceName, controller.ndiVideo.enabled {
                    Text("Advertising as: \(activeName)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                }

                HStack(spacing: 10) {
                    Text("Stream Name")
                        .font(.caption)
                        .frame(width: 90, alignment: .leading)
                    TextField("AcidScope", text: $streamNameDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                        .onSubmit { applyNDIIdentityDrafts() }

                    Text("Groups")
                        .font(.caption)
                    TextField("Optional (e.g. Public)", text: $groupsDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                        .frame(maxWidth: 160)
                        .onSubmit { applyNDIIdentityDrafts() }

                    Button("Apply") {
                        applyNDIIdentityDrafts()
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 14) {
                    Picker("Resolution", selection: ndiResolutionBinding) {
                        Text("Match Canvas (\(controller.renderWidth)×\(controller.renderHeight))").tag("matchCanvas")
                        Divider()
                        Text("1280×720").tag("1280x720")
                        Text("1920×1080").tag("1920x1080")
                        Text("2560×1440").tag("2560x1440")
                        Text("3840×2160").tag("3840x2160")
                        let currentKey = "\(controller.ndiVideo.width)x\(controller.ndiVideo.height)"
                        if !controller.ndiMatchCanvasResolution && !Self.ndiStandardResolutions.contains(currentKey) {
                            Text("\(controller.ndiVideo.width)×\(controller.ndiVideo.height) (Custom)").tag(currentKey)
                        }
                    }
                    .frame(width: 220)

                    Picker("FPS", selection: Binding(
                        get: { controller.ndiVideo.fps },
                        set: { fps in
                            controller.updateNDIVideo { c in
                                NDIVideoState(
                                    enabled: c.enabled, streamName: c.streamName, groups: c.groups,
                                    width: c.width, height: c.height, fps: fps,
                                    pixelFormat: c.pixelFormat, includeAudio: c.includeAudio,
                                    hudBurnIn: c.hudBurnIn, pauseWhenNoReceivers: c.pauseWhenNoReceivers,
                                    receiverCount: c.receiverCount
                                )
                            }
                        }
                    )) {
                        Text("30").tag(30.0)
                        Text("59.94").tag(59.94)
                        Text("60").tag(60.0)
                    }
                    .frame(width: 120)

                    Picker("Format", selection: Binding(
                        get: { controller.ndiVideo.pixelFormat },
                        set: { fmt in
                            controller.updateNDIVideo { c in
                                NDIVideoState(
                                    enabled: c.enabled, streamName: c.streamName, groups: c.groups,
                                    width: c.width, height: c.height, fps: c.fps,
                                    pixelFormat: fmt, includeAudio: c.includeAudio,
                                    hudBurnIn: c.hudBurnIn, pauseWhenNoReceivers: c.pauseWhenNoReceivers,
                                    receiverCount: c.receiverCount
                                )
                            }
                        }
                    )) {
                        Text("UYVY 4:2:2").tag(NDIPixelFormat.uyvy)
                        Text("BGRA 4:4:4").tag(NDIPixelFormat.bgra)
                    }
                    .frame(width: 165)
                }
                .font(.caption)

                HStack(spacing: 16) {
                    Toggle("Include Audio", isOn: Binding(
                        get: { controller.ndiVideo.includeAudio },
                        set: { val in
                            controller.updateNDIVideo { c in
                                NDIVideoState(
                                    enabled: c.enabled, streamName: c.streamName, groups: c.groups,
                                    width: c.width, height: c.height, fps: c.fps,
                                    pixelFormat: c.pixelFormat, includeAudio: val,
                                    hudBurnIn: c.hudBurnIn, pauseWhenNoReceivers: c.pauseWhenNoReceivers,
                                    receiverCount: c.receiverCount
                                )
                            }
                        }
                    ))
                    Toggle("Include HUD", isOn: Binding(
                        get: { controller.ndiVideo.hudBurnIn },
                        set: { val in
                            controller.updateNDIVideo { c in
                                NDIVideoState(
                                    enabled: c.enabled, streamName: c.streamName, groups: c.groups,
                                    width: c.width, height: c.height, fps: c.fps,
                                    pixelFormat: c.pixelFormat, includeAudio: c.includeAudio,
                                    hudBurnIn: val, pauseWhenNoReceivers: c.pauseWhenNoReceivers,
                                    receiverCount: c.receiverCount
                                )
                            }
                        }
                    ))
                    Toggle("Pause When No Receivers Detected", isOn: Binding(
                        get: { controller.ndiVideo.pauseWhenNoReceivers },
                        set: { val in
                            controller.updateNDIVideo { c in
                                NDIVideoState(
                                    enabled: c.enabled, streamName: c.streamName, groups: c.groups,
                                    width: c.width, height: c.height, fps: c.fps,
                                    pixelFormat: c.pixelFormat, includeAudio: c.includeAudio,
                                    hudBurnIn: c.hudBurnIn, pauseWhenNoReceivers: val,
                                    receiverCount: c.receiverCount
                                )
                            }
                        }
                    ))
                }
                .font(.caption)
            }
            .padding(6)
        } label: {
            Label("NDI Output", systemImage: "network")
        }
    }

    private func sliderRow(
        label: String,
        value: Double,
        range: ClosedRange<Double>,
        unit: String,
        palette: AcidScopePalette,
        onChange: @escaping @MainActor (Double) -> Void
    ) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(palette.primaryText)
                .frame(width: 120, alignment: .leading)
            Slider(value: Binding(get: { value }, set: { val in
                MainActor.assumeIsolated { onChange(val) }
            }), in: range)
            Text(String(format: "%.1f%@", value, unit))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.primaryText)
                .frame(width: 56, alignment: .trailing)
        }
    }
}
