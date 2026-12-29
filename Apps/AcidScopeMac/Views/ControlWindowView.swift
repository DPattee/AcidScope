import AcidScopeControl
import AcidScopeProtocol
import SwiftUI

struct ControlWindowView: View {
    @Bindable var controller: AcidScopeAppController
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var selectedTab: ControlTab = .presets
    @State private var presetBrowserState = PresetBrowserState()
    @State private var selectedAudioSourceTab: AudioSourceTab?
    @State private var selectedOutputTab: OutputTab?
    @State private var isEngineTuningExpanded = false

    enum ControlTab: String, CaseIterable, Identifiable {
        case presets = "Presets"
        case audio = "Inputs"
        case outputs = "Outputs"
        case network = "Network"
        case settings = "Settings"

        var id: String { rawValue }
        var icon: String {
            switch self {
            case .presets: return "sparkles"
            case .audio: return "waveform"
            case .outputs: return "display"
            case .network: return "network"
            case .settings: return "gearshape"
            }
        }
    }

    var body: some View {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )

        VStack(spacing: 0) {
            // Top deck: live mini-preview + LCD ticker + transport + VU meters
            HStack(spacing: 14) {
                MetalPreviewView(
                    surfacePool: controller.surfacePool,
                    scalingMode: controller.aspectScalingMode,
                    targetFPS: 30,
                    onVisibilityChanged: { visible in
                        controller.setControlPreviewVisible(visible)
                    }
                )
                .frame(width: 240, height: 135)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(palette.bezel, lineWidth: 1)
                )
                .onTapGesture(count: 2) {
                    controller.setVisualizerOpen(!controller.isVisualizerOpen)
                }

                VStack(alignment: .leading, spacing: 8) {
                    // LCD preset ticker
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(controller.currentPreset?.title ?? "No Preset Loaded")
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                                .foregroundStyle(palette.usesNativeChrome ? palette.primaryText : palette.accent)
                                .lineLimit(1)
                            Text(subtitleText)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(palette.usesNativeChrome ? palette.secondaryText : palette.secondaryAccent)
                                .lineLimit(1)
                        }
                        Spacer()
                        TopDeckMetricsView(
                            telemetry: controller.telemetry,
                            ndiVideo: controller.ndiVideo,
                            renderWidth: controller.renderWidth,
                            renderHeight: controller.renderHeight,
                            palette: palette
                        )
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(palette.lcdBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(palette.lcdBorder, lineWidth: 1)
                    )

                    // Transport controls
                    HStack(spacing: 6) {
                        transportButton(icon: "backward.fill", palette: palette, help: "Previous Preset") {
                            controller.previousPreset()
                        }
                        transportButton(
                            icon: controller.playback.isPaused ? "play.fill" : "pause.fill",
                            active: controller.playback.isPaused,
                            palette: palette,
                            help: "Pause / Resume"
                        ) {
                            controller.togglePause()
                        }
                        transportButton(
                            icon: controller.playback.isPresetLocked ? "lock.fill" : "lock.open",
                            active: controller.playback.isPresetLocked,
                            palette: palette,
                            help: "Lock Preset"
                        ) {
                            controller.toggleLock()
                        }
                        transportButton(
                            icon: "shuffle",
                            active: controller.playback.isShuffled,
                            palette: palette,
                            help: "Shuffle"
                        ) {
                            controller.toggleShuffle()
                        }
                        transportButton(icon: "die.face.5", palette: palette, help: "Random Preset") {
                            controller.randomPreset()
                        }
                        transportButton(icon: "forward.fill", palette: palette, help: "Next Preset") {
                            controller.nextPreset()
                        }
                        transportButton(
                            icon: (controller.currentPreset?.isFavorite == true) ? "star.fill" : "star",
                            active: controller.currentPreset?.isFavorite == true,
                            palette: palette,
                            help: "Favorite Preset"
                        ) {
                            controller.toggleFavorite()
                        }
                        Spacer()
                        Button(controller.isVisualizerOpen ? "Hide Visualizer" : "Show Visualizer") {
                            controller.setVisualizerOpen(!controller.isVisualizerOpen)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent)
                        .foregroundStyle(palette.accentForeground)
                        .controlSize(.small)
                    }

                    TopDeckVUMeterView(telemetry: controller.telemetry, palette: palette)
                }
            }
            .padding(14)
            .background(palette.panelSurface)

            if let error = controller.lastError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.warning)
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(2)
                    Spacer()
                    Button("Dismiss") { controller.lastError = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .foregroundStyle(palette.primaryText)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(palette.danger.opacity(0.20))
            }

            Divider()
                .overlay(palette.bezel.opacity(0.6))

            // Tabs + Content
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(ControlTab.allCases) { tab in
                        Button {
                            selectedTab = tab
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: tab.icon)
                                    .frame(width: 16)
                                Text(tab.rawValue)
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(selectedTab == tab ? palette.accent.opacity(0.18) : Color.clear)
                            )
                            .foregroundStyle(selectedTab == tab ? palette.accent : palette.primaryText)
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()
                }
                .padding(10)
                .frame(width: 168)
                .background(palette.panelSurface.opacity(0.75))

                Divider()
                    .overlay(palette.bezel.opacity(0.6))

                Group {
                    switch selectedTab {
                    case .presets:
                        PresetBrowserView(controller: controller, state: $presetBrowserState)
                    case .audio:
                        AudioPanelView(controller: controller, selectedSourceTab: $selectedAudioSourceTab)
                    case .outputs:
                        OutputsPanelView(
                            controller: controller,
                            selectedOutputTab: $selectedOutputTab,
                            isEngineTuningExpanded: $isEngineTuningExpanded
                        )
                    case .network:
                        NetworkPanelView(controller: controller)
                    case .settings:
                        SettingsPanelView(controller: controller)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .environment(\.acidScopePalette, palette)
        .background(palette.windowBackground)
        .foregroundStyle(palette.primaryText)
        .tint(palette.accent)
        .preferredColorScheme(controller.appearanceMode.preferredColorScheme)
        .frame(minWidth: 880, minHeight: 540)
    }

    private var subtitleText: String {
        let author = controller.currentPreset?.author ?? "Unknown"
        let src = controller.activeAudioSource.displayName
        let playlist = controller.activePlaylist.map { " · Playlist: \($0.name)" } ?? ""
        let lock = controller.playback.isPresetLocked ? " · LOCKED" : ""
        return "\(author) · Audio: \(src)\(playlist)\(lock)"
    }

    private func transportButton(
        icon: String,
        active: Bool = false,
        palette: AcidScopePalette,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 24)
                .foregroundStyle(active ? palette.accentForeground : palette.primaryText)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(active ? palette.accent : palette.controlFill)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct TopDeckMetricsView: View {
    let telemetry: TelemetryStore
    let ndiVideo: NDIVideoState
    let renderWidth: Int
    let renderHeight: Int
    let palette: AcidScopePalette

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 6) {
                if ndiVideo.enabled {
                    let isStandby = ndiVideo.pauseWhenNoReceivers && ndiVideo.receiverCount == 0
                    AcidScopeStatusBadge(
                        label: isStandby ? "NDI PAUSED" : "NDI · \(ndiVideo.receiverCount) RX",
                        color: isStandby ? palette.warning : palette.accent
                    )
                }
                Text(String(format: "%.0f FPS", telemetry.metrics.renderFps))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.accent)
            }
            Text("\(renderWidth)×\(renderHeight) · \(String(format: "%.1f ms", telemetry.metrics.gpuFrameMs))")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(palette.secondaryText)
        }
    }
}

private struct TopDeckVUMeterView: View {
    let telemetry: TelemetryStore
    let palette: AcidScopePalette

    var body: some View {
        VUMeterView(levels: telemetry.audioLevels, palette: palette)
    }
}
