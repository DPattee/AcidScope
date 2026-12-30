import AcidScopeProtocol
import SwiftUI

struct OutputsControlsView: View {
    let manager: RemoteConnectionManager
    let settings: RemoteSettingsStore

    @Environment(\.colorScheme) private var systemColorScheme

    private var palette: AcidScopeiOSPalette {
        AcidScopeiOSTheme.palette(
            for: settings.themeMode,
            appearance: settings.appearanceMode,
            system: systemColorScheme
        )
    }

    var body: some View {
        NavigationStack {
            Group {
                if !manager.connectionStatus.isConnected || manager.snapshot == nil {
                    ContentUnavailableView(
                        "Not Connected",
                        systemImage: "display.trianglebadge.exclamationmark",
                        description: Text("Connect to a paired Mac to view and control outputs.")
                    )
                } else if let snapshot = manager.snapshot {
                    ScrollView {
                        VStack(spacing: 14) {
                            localVisualizerCard(snapshot.video.local)
                            ndiOutputCard(snapshot.video.ndi)
                            audioCard(snapshot.audio)
                            telemetryCard(snapshot.metrics)

                            Text("Audio source routing, display selection, and NDI stream settings are configured directly on your Mac host.")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 8)
                        }
                        .padding(14)
                    }
                    .refreshable {
                        await manager.refreshAll()
                    }
                }
            }
            .background(palette.windowBackground)
            .navigationTitle("Outputs & Audio")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func localVisualizerCard(_ local: LocalVideoState) -> some View {
        cardContainer(
            title: "LOCAL VISUALIZER",
            icon: "display",
            badgeText: local.enabled ? "ACTIVE" : "STOPPED",
            badgeColor: local.enabled ? palette.accent : palette.secondaryText
        ) {
            Button {
                Task {
                    if local.enabled {
                        await manager.stopVisualizer(local: true)
                    } else {
                        await manager.startVisualizer(local: true)
                    }
                }
            } label: {
                Label(
                    local.enabled ? "Stop Local Visualizer" : "Start Local Visualizer",
                    systemImage: local.enabled ? "stop.fill" : "play.fill"
                )
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(local.enabled ? palette.danger : palette.accent)
            .foregroundStyle(local.enabled ? Color.white : palette.accentForeground)

            Divider().overlay(palette.bezel.opacity(0.5))

            detailRow(label: "Display Mode", value: displayModeLabel(local.mode))
            detailRow(label: "Target FPS", value: "\(local.fps) fps")
            detailRow(label: "HUD Mode", value: local.hudMode.rawValue.capitalized)
        }
    }

    private func ndiOutputCard(_ ndi: NDIVideoState) -> some View {
        let badge: (String, Color) = {
            if !ndi.enabled { return ("OFF", palette.secondaryText) }
            if ndi.pauseWhenNoReceivers && ndi.receiverCount == 0 {
                return ("STANDBY", palette.warning)
            }
            return ("STREAMING", palette.accent)
        }()

        return cardContainer(
            title: "NDI OUTPUT",
            icon: "network",
            badgeText: badge.0,
            badgeColor: badge.1
        ) {
            Button {
                Task {
                    if ndi.enabled {
                        await manager.stopVisualizer(ndi: true)
                    } else {
                        await manager.startVisualizer(ndi: true)
                    }
                }
            } label: {
                Label(
                    ndi.enabled ? "Stop NDI Output" : "Start NDI Output",
                    systemImage: ndi.enabled ? "stop.fill" : "dot.radiowaves.left.and.right"
                )
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(ndi.enabled ? palette.danger : palette.accent)
            .foregroundStyle(ndi.enabled ? Color.white : palette.accentForeground)

            Divider().overlay(palette.bezel.opacity(0.5))

            detailRow(label: "Receivers", value: "\(ndi.receiverCount)")
            detailRow(label: "Stream Name", value: ndi.streamName)
            if let groups = ndi.groups, !groups.isEmpty {
                detailRow(label: "Groups", value: groups)
            }
            detailRow(label: "Format", value: "\(ndi.width)×\(ndi.height) @ \(String(format: "%.0f", ndi.fps)) fps")
            detailRow(label: "Pixel Format", value: ndi.pixelFormat.rawValue.uppercased())
            detailRow(label: "Audio Passthrough", value: ndi.includeAudio ? "On" : "Off")
            detailRow(label: "Pause w/o Receivers", value: ndi.pauseWhenNoReceivers ? "On" : "Off")
        }
    }

    private func audioCard(_ audio: AudioState) -> some View {
        let isMuted = audio.settings.isMuted
        return cardContainer(
            title: "AUDIO INPUT",
            icon: "waveform",
            badgeText: isMuted ? "MUTED" : (audio.isSilent ? "SILENT" : "ACTIVE"),
            badgeColor: isMuted ? palette.danger : (audio.isSilent ? palette.warning : palette.accent)
        ) {
            Button {
                Task { await manager.setAudioMuted(!isMuted) }
            } label: {
                Label(
                    isMuted ? "Unmute Audio" : "Mute Audio",
                    systemImage: isMuted ? "speaker.wave.2.fill" : "speaker.slash.fill"
                )
                .font(.subheadline.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .tint(isMuted ? palette.accent : palette.danger)

            if audio.permissionStatus == .deniedOrSilent {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(palette.warning)
                    Text("System audio capture appears silent or denied on your Mac.")
                        .font(.caption)
                        .foregroundStyle(palette.primaryText)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.warning.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            }

            Divider().overlay(palette.bezel.opacity(0.5))

            detailRow(label: "Source", value: audio.activeSource.displayName)
            detailRow(label: "Type", value: sourceTypeLabel(audio.activeSource.type))
            if let sr = audio.activeSource.sampleRate {
                detailRow(label: "Sample Rate", value: String(format: "%.0f Hz", sr))
            }
            if let channels = audio.activeSource.channels {
                detailRow(label: "Channels", value: "\(channels)")
            }
            if let ndiState = audio.activeSource.ndiConnectionState {
                detailRow(label: "NDI Link", value: ndiState.rawValue.capitalized)
            }
            detailRow(label: "Input Gain", value: String(format: "%+.1f dB", audio.settings.gainDb))
            detailRow(label: "AGC", value: audio.settings.agcEnabled ? "On" : "Off")
            detailRow(
                label: "EQ Sensitivity",
                value: String(
                    format: "B %.1f× · M %.1f× · T %.1f×",
                    audio.settings.bassSensitivity,
                    audio.settings.midSensitivity,
                    audio.settings.trebleSensitivity
                )
            )
        }
    }

    private func telemetryCard(_ metrics: RenderMetrics) -> some View {
        cardContainer(
            title: "HOST TELEMETRY",
            icon: "speedometer",
            badgeText: String(format: "%.1f FPS", metrics.renderFps),
            badgeColor: palette.secondaryAccent
        ) {
            detailRow(label: "Render Frame Rate", value: String(format: "%.1f fps", metrics.renderFps))
            detailRow(label: "Frame Time", value: String(format: "%.2f ms", metrics.gpuFrameMs))
            detailRow(label: "NDI Receivers", value: "\(metrics.ndiReceiverCount)")
            detailRow(label: "Dropped Frames", value: "\(metrics.droppedFrames)")
        }
    }

    private func cardContainer<Content: View>(
        title: String,
        icon: String,
        badgeText: String,
        badgeColor: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                Text(badgeText)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(badgeColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(badgeColor.opacity(0.14), in: Capsule())
            }
            content()
        }
        .padding(12)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(palette.bezel, lineWidth: 1)
        )
    }

    private func detailRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            Spacer()
            Text(value)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
        }
    }

    private func displayModeLabel(_ mode: LocalDisplayMode) -> String {
        switch mode {
        case .windowed: return "Windowed"
        case .fullscreen: return "Fullscreen"
        case .borderlessFullscreen: return "Borderless Fullscreen"
        }
    }

    private func sourceTypeLabel(_ type: AudioSourceType) -> String {
        switch type {
        case .systemTap: return "System Audio Tap"
        case .appTap: return "Per-App Tap"
        case .inputDevice: return "Input Device"
        case .ndi: return "NDI Audio"
        }
    }
}
