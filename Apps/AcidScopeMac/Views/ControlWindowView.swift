import AcidScopeControl
import AcidScopeProtocol
import SwiftUI

struct ControlWindowView: View {
    @Bindable var controller: AcidScopeAppController
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var selectedTab: ControlTab = .presets
    @State private var selectedAudioSourceTab: AudioSourceTab?
    @State private var selectedOutputTab: OutputTab?
    @State private var isEngineTuningExpanded = false

    enum ControlTab: String, CaseIterable, Identifiable {
        case presets = "Presets"
        case audio = "Inputs"
        case outputs = "Outputs"

        var id: String { rawValue }
        var icon: String {
            switch self {
            case .presets: return "sparkles"
            case .audio: return "waveform"
            case .outputs: return "display"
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
                        TopDeckMetricsView(controller: controller, palette: palette)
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
                        Button(controller.isVisualizerOpen ? "Hide Visualizer" : "Open Visualizer") {
                            controller.setVisualizerOpen(!controller.isVisualizerOpen)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(palette.accent)
                        .foregroundStyle(palette.accentForeground)
                        .controlSize(.small)
                    }

                    TopDeckVUMeterView(controller: controller, palette: palette)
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

                    themeSelectorBox(palette: palette)
                }
                .padding(10)
                .frame(width: 168)
                .background(palette.panelSurface.opacity(0.75))

                Divider()
                    .overlay(palette.bezel.opacity(0.6))

                Group {
                    switch selectedTab {
                    case .presets:
                        PresetBrowserView(controller: controller)
                    case .audio:
                        AudioPanelView(controller: controller, selectedSourceTab: $selectedAudioSourceTab)
                    case .outputs:
                        OutputsPanelView(
                            controller: controller,
                            selectedOutputTab: $selectedOutputTab,
                            isEngineTuningExpanded: $isEngineTuningExpanded
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(palette.windowBackground)
        .foregroundStyle(palette.primaryText)
        .tint(palette.accent)
        .preferredColorScheme(controller.appearanceMode.preferredColorScheme)
        .frame(minWidth: 880, minHeight: 540)
    }

    private func themeSelectorBox(palette: AcidScopePalette) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("COLOR SCHEME")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 0)
                HStack(spacing: 3) {
                    ForEach(Array(palette.swatchColors.enumerated()), id: \.offset) { _, color in
                        Circle()
                            .fill(color)
                            .frame(width: 7, height: 7)
                            .overlay(
                                Circle()
                                    .stroke(palette.primaryText.opacity(0.22), lineWidth: 0.5)
                            )
                    }
                }
            }

            Menu {
                ForEach(UIThemeMode.allCases) { mode in
                    Button {
                        controller.themeMode = mode
                    } label: {
                        HStack {
                            Text(mode.label)
                            if controller.themeMode == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(controller.themeMode.shortLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(palette.controlFill)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(palette.bezel, lineWidth: 1)
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel("Color Scheme")

            Picker("Appearance", selection: $controller.appearanceMode) {
                ForEach(UIAppearanceMode.allCases) { mode in
                    Image(systemName: appearanceIcon(for: mode))
                        .accessibilityLabel(mode.label)
                        .help("\(mode.label) Mode")
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            Text(palette.tagline)
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
        .padding(8)
        .background(palette.cardSurface.opacity(palette.usesNativeChrome ? 0.65 : 1.0))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(palette.bezel, lineWidth: 1)
        )
    }

    private func appearanceIcon(for mode: UIAppearanceMode) -> String {
        switch mode {
        case .dark: return "moon.fill"
        case .light: return "sun.max.fill"
        case .system: return "circle.lefthalf.filled"
        }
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
    let controller: AcidScopeAppController
    let palette: AcidScopePalette

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            HStack(spacing: 6) {
                if controller.ndiVideo.enabled {
                    let isStandby = controller.ndiVideo.pauseWhenNoReceivers && controller.ndiVideo.receiverCount == 0
                    let badgeColor = isStandby ? palette.warning : palette.accent
                    Text(isStandby ? "NDI PAUSED" : "NDI · \(controller.ndiVideo.receiverCount) RX")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(badgeColor.opacity(0.18))
                        .foregroundStyle(badgeColor)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                Text(String(format: "%.0f FPS", controller.metrics.renderFps))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(palette.accent)
            }
            Text("\(controller.renderWidth)×\(controller.renderHeight) · \(String(format: "%.1f ms", controller.metrics.gpuFrameMs))")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(palette.secondaryText)
        }
    }
}

private struct TopDeckVUMeterView: View {
    let controller: AcidScopeAppController
    let palette: AcidScopePalette

    var body: some View {
        VUMeterView(levels: controller.audioLevels, palette: palette)
    }
}
