import AcidScopeControl
import AcidScopeProtocol
import SwiftUI

struct ControlWindowView: View {
    @Bindable var controller: AcidScopeAppController
    @State private var selectedTab: ControlTab = .presets

    enum ControlTab: String, CaseIterable, Identifiable {
        case presets = "Presets"
        case audio = "Audio"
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
        let isAcid = controller.themeMode == .acid90s
        let accent = AcidScopeTheme.accent(for: controller.themeMode)

        VStack(spacing: 0) {
            // Top deck: live mini-preview + LCD ticker + transport + VU meters
            HStack(spacing: 14) {
                MetalPreviewView(
                    surfacePool: controller.surfacePool,
                    scalingMode: controller.aspectScalingMode,
                    targetFPS: 30
                )
                .frame(width: 240, height: 135)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isAcid ? AcidScopeTheme.bezel : Color.secondary.opacity(0.3), lineWidth: 1)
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
                                .foregroundStyle(isAcid ? AcidScopeTheme.phosphorGreen : .primary)
                                .lineLimit(1)
                            Text(subtitleText)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(isAcid ? AcidScopeTheme.amber : .secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(String(format: "%.0f FPS", controller.metrics.renderFps))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(accent)
                            Text(String(format: "%.1f ms", controller.metrics.gpuFrameMs))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(isAcid ? AcidScopeTheme.lcdBackground : Color(nsColor: .textBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(isAcid ? AcidScopeTheme.phosphorGreen.opacity(0.25) : Color.secondary.opacity(0.2), lineWidth: 1)
                    )

                    // Transport controls
                    HStack(spacing: 6) {
                        transportButton(icon: "backward.fill", help: "Previous Preset") {
                            controller.previousPreset()
                        }
                        transportButton(
                            icon: controller.playback.isPaused ? "play.fill" : "pause.fill",
                            active: controller.playback.isPaused,
                            help: "Pause / Resume"
                        ) {
                            controller.togglePause()
                        }
                        transportButton(
                            icon: controller.playback.isPresetLocked ? "lock.fill" : "lock.open",
                            active: controller.playback.isPresetLocked,
                            help: "Lock Preset"
                        ) {
                            controller.toggleLock()
                        }
                        transportButton(
                            icon: "shuffle",
                            active: controller.playback.isShuffled,
                            help: "Shuffle"
                        ) {
                            controller.toggleShuffle()
                        }
                        transportButton(icon: "die.face.5", help: "Random Preset") {
                            controller.randomPreset()
                        }
                        transportButton(icon: "forward.fill", help: "Next Preset") {
                            controller.nextPreset()
                        }
                        transportButton(
                            icon: (controller.currentPreset?.isFavorite == true) ? "star.fill" : "star",
                            active: controller.currentPreset?.isFavorite == true,
                            help: "Favorite Preset"
                        ) {
                            controller.toggleFavorite()
                        }
                        Spacer()
                        Button(controller.isVisualizerOpen ? "Hide Visualizer" : "Open Visualizer") {
                            controller.setVisualizerOpen(!controller.isVisualizerOpen)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isAcid ? AcidScopeTheme.phosphorGreen : .accentColor)
                        .foregroundStyle(isAcid ? .black : .white)
                        .controlSize(.small)
                    }

                    VUMeterView(levels: controller.audioLevels, themeMode: controller.themeMode)
                }
            }
            .padding(14)
            .background(AcidScopeTheme.surface(for: controller.themeMode))

            if let error = controller.lastError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text(error)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer()
                    Button("Dismiss") { controller.lastError = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.2))
            }

            Divider()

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
                                    .fill(selectedTab == tab ? accent.opacity(0.18) : Color.clear)
                            )
                            .foregroundStyle(selectedTab == tab ? accent : .primary)
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    Picker("Theme", selection: $controller.themeMode) {
                        ForEach(UIThemeMode.allCases) { mode in
                            Text(mode == .acid90s ? "90s Acid" : "Native").tag(mode)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                }
                .padding(10)
                .frame(width: 135)
                .background(AcidScopeTheme.surface(for: controller.themeMode).opacity(0.6))

                Divider()

                Group {
                    switch selectedTab {
                    case .presets:
                        PresetBrowserView(controller: controller)
                    case .audio:
                        AudioPanelView(controller: controller)
                    case .outputs:
                        OutputsPanelView(controller: controller)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AcidScopeTheme.background(for: controller.themeMode))
        .preferredColorScheme(isAcid ? .dark : nil)
        .frame(minWidth: 780, minHeight: 540)
    }

    private var subtitleText: String {
        let author = controller.currentPreset?.author ?? "Unknown"
        let src = controller.activeAudioSource.displayName
        let lock = controller.playback.isPresetLocked ? " · LOCKED" : ""
        return "\(author) · Audio: \(src)\(lock)"
    }

    private func transportButton(
        icon: String,
        active: Bool = false,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        let accent = AcidScopeTheme.accent(for: controller.themeMode)
        return Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 24)
                .foregroundStyle(active ? (controller.themeMode == .acid90s ? .black : .white) : .primary)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(active ? accent : Color.white.opacity(0.08))
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
