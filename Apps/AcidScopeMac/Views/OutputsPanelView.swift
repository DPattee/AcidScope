import AcidScopeControl
import AcidScopeProtocol
import AcidScopeRender
import SwiftUI

enum OutputTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case localDisplay = "Local Display"
    case ndiOutput = "NDI Output"

    var id: String { rawValue }
    var title: String { rawValue }

    var icon: String {
        switch self {
        case .localDisplay: return "display"
        case .ndiOutput: return "network"
        }
    }
}

struct OutputsPanelView: View {
    @Bindable var controller: AcidScopeAppController
    @Binding var selectedOutputTab: OutputTab?
    @Binding var isEngineTuningExpanded: Bool
    @Environment(\.acidScopePalette) private var palette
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
        case .localDisplay: return controller.isVisualizerOpen
        case .ndiOutput: return controller.ndiVideo.enabled
        }
    }

    private var ndiStatusBadge: (label: String, color: Color) {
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
        controller.mutateNDIVideo { current in
            current.streamName = name
            current.groups = groups.isEmpty ? nil : groups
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
                controller.mutateNDIVideo {
                    $0.width = parts[0]
                    $0.height = parts[1]
                }
            }
        )
    }

    private static let ndiStandardResolutions = ["1280x720", "1920x1080", "2560x1440", "3840x2160"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                AcidScopeTabbedBox(
                    tabs: OutputTab.allCases,
                    selectedTab: effectiveSelectedTab,
                    palette: palette,
                    onSelect: { selectedOutputTab = $0 }
                ) { tab, isSelected in
                    let isEnabled = isOptionEnabled(tab)
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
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
                } content: {
                    switch effectiveSelectedTab {
                    case .localDisplay:
                        localDisplaySection
                    case .ndiOutput:
                        ndiOutputSection
                    }
                }

                AcidScopeCollapsibleGroupBox(
                    title: "Engine Tuning",
                    isExpanded: $isEngineTuningExpanded,
                    palette: palette
                ) {
                    engineTuningSection
                }

                GroupBox("Keyboard Shortcuts (Visualizer Window)") {
                    Text("Space: Lock · ←/→: Prev/Next · ⌥←/→: Hard Cut · R: Random · F: Borderless Fullscreen · H: Cycle HUD · L: Favorite · M: Mute · P: Pause · N: Toggle NDI · Esc: Exit Fullscreen")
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

    private var engineTuningSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            AcidScopeLabeledSliderRow(
                label: "Preset Duration",
                value: controller.playback.presetDurationSec,
                range: 5...120,
                unit: "s",
                palette: palette
            ) { val in
                controller.mutatePlayback { $0.presetDurationSec = val }
            }

            AcidScopeLabeledSliderRow(
                label: "Soft Cut Duration",
                value: controller.playback.softCutDurationSec,
                range: 0.5...10,
                unit: "s",
                palette: palette
            ) { val in
                controller.mutatePlayback { $0.softCutDurationSec = val }
            }

            AcidScopeLabeledSliderRow(
                label: "Beat Sensitivity",
                value: controller.playback.beatSensitivity,
                range: 0.2...3.0,
                unit: "×",
                palette: palette
            ) { val in
                controller.mutatePlayback { $0.beatSensitivity = val }
            }

            HStack(spacing: 16) {
                Toggle("Beat-Driven Hard Cuts", isOn: Binding(
                    get: { controller.playback.hardCutEnabled },
                    set: { val in controller.mutatePlayback { $0.hardCutEnabled = val } }
                ))

                Picker("Mesh Quality", selection: Binding(
                    get: { controller.playback.meshWidth },
                    set: { w in
                        let h = (w * 3) / 4
                        controller.mutatePlayback {
                            $0.meshWidth = w
                            $0.meshHeight = h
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

            AcidScopeLabeledSliderRow(
                label: "Hard Cut Sensitivity",
                value: controller.playback.hardCutSensitivity,
                range: 0.5...5.0,
                unit: "×",
                palette: palette
            ) { val in
                controller.mutatePlayback { $0.hardCutSensitivity = val }
            }
            .disabled(!controller.playback.hardCutEnabled)
            .opacity(controller.playback.hardCutEnabled ? 1.0 : 0.5)

            AcidScopeLabeledSliderRow(
                label: "Hard Cut Min Delay",
                value: controller.playback.hardCutDurationSec,
                range: 5.0...120.0,
                unit: "s",
                palette: palette
            ) { val in
                controller.mutatePlayback { $0.hardCutDurationSec = val }
            }
            .disabled(!controller.playback.hardCutEnabled)
            .opacity(controller.playback.hardCutEnabled ? 1.0 : 0.5)
        }
        .padding(6)
    }

    private var localDisplaySection: some View {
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

            AcidScopeLabeledSliderRow(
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
    }

    private var ndiOutputSection: some View {
        let badge = ndiStatusBadge
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Toggle("Enable NDI", isOn: Binding(
                    get: { controller.ndiVideo.enabled },
                    set: { controller.setNDIVideoEnabled($0) }
                ))
                .font(.caption.weight(.semibold))

                AcidScopeStatusBadge(label: badge.label, color: badge.color)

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
                    set: { fps in controller.mutateNDIVideo { $0.fps = fps } }
                )) {
                    Text("30").tag(30.0)
                    Text("59.94").tag(59.94)
                    Text("60").tag(60.0)
                }
                .frame(width: 120)

                Picker("Format", selection: Binding(
                    get: { controller.ndiVideo.pixelFormat },
                    set: { fmt in controller.mutateNDIVideo { $0.pixelFormat = fmt } }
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
                    set: { val in controller.mutateNDIVideo { $0.includeAudio = val } }
                ))
                .help("Streams clean pre-filter stereo audio alongside NDI video (respects Mute; ignores Gain, AGC, and band sliders).")
                Toggle("Include HUD", isOn: Binding(
                    get: { controller.ndiVideo.hudBurnIn },
                    set: { val in controller.mutateNDIVideo { $0.hudBurnIn = val } }
                ))
                Toggle("Pause When No Receivers Detected", isOn: Binding(
                    get: { controller.ndiVideo.pauseWhenNoReceivers },
                    set: { val in controller.mutateNDIVideo { $0.pauseWhenNoReceivers = val } }
                ))
            }
            .font(.caption)
        }
    }
}
