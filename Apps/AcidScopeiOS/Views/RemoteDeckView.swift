import AcidScopeProtocol
import SwiftUI

struct RemoteDeckView: View {
    let manager: RemoteConnectionManager
    let hostStore: PairedHostStore
    let settings: RemoteSettingsStore
    let onOpenHostsTab: () -> Void
    let onRequestPairing: (PairingInitialTarget) -> Void
    let onRequestQRScanner: () -> Void

    @Environment(\.colorScheme) private var systemColorScheme

    @State private var beatSensitivityDraft: Double = 1.0
    @State private var presetDurationDraft: Double = 30.0
    @State private var softCutDurationDraft: Double = 3.0
    @State private var isEditingSliders: Bool = false
    @State private var sliderDebounceTask: Task<Void, Never>?

    private var palette: AcidScopeiOSPalette {
        AcidScopeiOSTheme.palette(
            for: settings.themeMode,
            appearance: settings.appearanceMode,
            system: systemColorScheme
        )
    }

    private var isVisualizerRunning: Bool {
        guard let video = manager.snapshot?.video else { return false }
        return video.local.enabled || video.ndi.enabled
    }

    var body: some View {
        NavigationStack {
            Group {
                if hostStore.activeHost == nil {
                    onboardingView
                } else {
                    deckScrollView
                }
            }
            .background(palette.windowBackground)
            .navigationTitle(hostStore.activeHost?.serverName ?? "AcidScope")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hostStore.activeHost != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        connectionPill
                    }
                }
                if hostStore.hosts.count > 1 {
                    ToolbarItem(placement: .topBarTrailing) {
                        hostSwitcherMenu
                    }
                }
            }
            .onAppear {
                manager.setRemoteDeckVisible(true)
                syncSliderDraftsFromSnapshot()
            }
            .onDisappear {
                manager.setRemoteDeckVisible(false)
            }
            .onChange(of: manager.snapshot?.playback) { _, _ in
                if !isEditingSliders {
                    syncSliderDraftsFromSnapshot()
                }
            }
        }
    }

    private var onboardingView: some View {
        ScrollView {
            VStack(spacing: 20) {
                Spacer(minLength: 32)

                Image(systemName: "waveform.path.ecg.rectangle")
                    .font(.system(size: 56))
                    .foregroundStyle(palette.accent)

                VStack(spacing: 8) {
                    Text("Connect to AcidScope")
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.primaryText)
                    Text("Discover a Mac on your local network, scan its pairing QR code, or enter a LAN / Tailscale address.")
                        .font(.subheadline)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 16)

                VStack(spacing: 12) {
                    Button {
                        onRequestQRScanner()
                    } label: {
                        Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.accent)
                    .foregroundStyle(palette.accentForeground)

                    Button {
                        onOpenHostsTab()
                    } label: {
                        Label("Browse LAN Macs", systemImage: "bonjour")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .tint(palette.accent)

                    Button {
                        onRequestPairing(.manual)
                    } label: {
                        Label("Enter Host Manually", systemImage: "keyboard")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderless)
                    .tint(palette.secondaryText)
                }
                .padding(.horizontal, 24)
            }
            .frame(maxWidth: .infinity)
            .padding()
        }
    }

    private var deckScrollView: some View {
        ScrollView {
            VStack(spacing: 14) {
                if manager.connectionStatus == .unauthorized {
                    unauthorizedBanner
                }

                if let error = manager.lastError, manager.connectionStatus != .unauthorized {
                    errorBanner(error)
                }

                LivePreviewCardView(
                    imageData: manager.previewImageData,
                    previewEnabled: settings.previewEnabled,
                    previewIdle: manager.previewIdle,
                    connectionStatus: manager.connectionStatus,
                    snapshot: manager.snapshot,
                    palette: palette,
                    onTogglePreview: {
                        settings.previewEnabled.toggle()
                        manager.updatePreviewPollingSettings()
                    },
                    onRefreshTap: {
                        Task { await manager.refreshSnapshotNow() }
                    },
                    onStartVisualizer: {
                        Task { await manager.startVisualizer() }
                    }
                )

                nowPlayingLCDCard
                vuMeterCard
                transportCard
                tuningSlidersCard
            }
            .padding(14)
        }
        .refreshable {
            await manager.refreshAll()
            if settings.previewEnabled {
                await manager.refreshSnapshotNow()
            }
        }
    }

    private var nowPlayingLCDCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(manager.snapshot?.currentPreset?.title ?? "No Preset Loaded")
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.usesNativeChrome ? palette.primaryText : palette.accent)
                        .lineLimit(2)

                    Text(manager.snapshot?.currentPreset?.author ?? "AcidScope")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.usesNativeChrome ? palette.secondaryText : palette.secondaryAccent)
                        .lineLimit(1)
                }

                Spacer()

                if manager.snapshot?.currentPreset?.isFavorite == true {
                    Image(systemName: "star.fill")
                        .foregroundStyle(palette.warning)
                        .font(.system(size: 14))
                }
            }

            HStack(spacing: 6) {
                if let playlistName = manager.snapshot?.activePlaylistName {
                    lcdTag(icon: "music.note.list", text: playlistName, color: palette.secondaryAccent)
                }
                if manager.snapshot?.playback.isPresetLocked == true {
                    lcdTag(icon: "lock.fill", text: "LOCKED", color: palette.warning)
                }
                if manager.snapshot?.playback.isPaused == true {
                    lcdTag(icon: "pause.fill", text: "PAUSED", color: palette.tertiaryAccent)
                }
                if manager.snapshot?.playback.isShuffled == true {
                    lcdTag(icon: "shuffle", text: "SHUFFLE", color: palette.accent)
                }
                if manager.snapshot?.audio.settings.isMuted == true {
                    lcdTag(icon: "speaker.slash.fill", text: "MUTED", color: palette.danger)
                }
                Spacer()
            }
        }
        .padding(12)
        .background(palette.lcdBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(palette.lcdBorder, lineWidth: 1)
        )
    }

    private var vuMeterCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("AUDIO LEVELS")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                if let source = manager.snapshot?.audio.activeSource.displayName {
                    Text(source)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }
            }
            VUMeterView(levels: manager.audioLevels, palette: palette)
        }
        .padding(12)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(palette.bezel, lineWidth: 1)
        )
    }

    private var transportCard: some View {
        let playback = manager.snapshot?.playback ?? PlaybackState()
        let isMuted = manager.snapshot?.audio.settings.isMuted ?? false

        return VStack(spacing: 10) {
            // Primary lifecycle + mute row
            HStack(spacing: 10) {
                Button {
                    Task {
                        if isVisualizerRunning {
                            await manager.stopVisualizer()
                        } else {
                            await manager.startVisualizer()
                        }
                    }
                } label: {
                    Label(
                        isVisualizerRunning ? "Stop Visualizer" : "Start Visualizer",
                        systemImage: isVisualizerRunning ? "stop.fill" : "play.fill"
                    )
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(isVisualizerRunning ? palette.danger : palette.accent)
                )
                .foregroundStyle(isVisualizerRunning ? Color.white : palette.accentForeground)
                .disabled(!manager.connectionStatus.isConnected)

                Button {
                    Task { await manager.setAudioMuted(!isMuted) }
                } label: {
                    Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 56, height: 46)
                }
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .fill(isMuted ? palette.danger.opacity(0.24) : palette.controlFill)
                )
                .foregroundStyle(isMuted ? palette.danger : palette.primaryText)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(isMuted ? palette.danger.opacity(0.6) : palette.bezel, lineWidth: 1)
                )
                .disabled(!manager.connectionStatus.isConnected)
                .accessibilityLabel(isMuted ? "Unmute Audio" : "Mute Audio")
            }

            // Preset transport grid (long-press Prev / Next / Random for hard cut)
            HStack(spacing: 8) {
                transportButton(
                    icon: "backward.fill",
                    label: "Prev",
                    active: false,
                    onTap: { Task { await manager.previousPreset(transition: .soft) } },
                    onLongPress: { Task { await manager.previousPreset(transition: .hard) } }
                )

                transportButton(
                    icon: playback.isPaused ? "play.fill" : "pause.fill",
                    label: playback.isPaused ? "Resume" : "Pause",
                    active: playback.isPaused,
                    onTap: {
                        Task { await manager.patchPlayback(PlaybackPatchRequest(isPaused: !playback.isPaused)) }
                    }
                )

                transportButton(
                    icon: playback.isPresetLocked ? "lock.fill" : "lock.open",
                    label: "Lock",
                    active: playback.isPresetLocked,
                    onTap: {
                        Task { await manager.patchPlayback(PlaybackPatchRequest(isPresetLocked: !playback.isPresetLocked)) }
                    }
                )

                transportButton(
                    icon: "shuffle",
                    label: "Shuffle",
                    active: playback.isShuffled,
                    onTap: {
                        Task { await manager.patchPlayback(PlaybackPatchRequest(isShuffled: !playback.isShuffled)) }
                    }
                )

                transportButton(
                    icon: "die.face.5",
                    label: "Random",
                    active: false,
                    onTap: { Task { await manager.randomPreset(transition: .soft) } },
                    onLongPress: { Task { await manager.randomPreset(transition: .hard) } }
                )

                transportButton(
                    icon: "forward.fill",
                    label: "Next",
                    active: false,
                    onTap: { Task { await manager.nextPreset(transition: .soft) } },
                    onLongPress: { Task { await manager.nextPreset(transition: .hard) } }
                )
            }
            .disabled(!manager.connectionStatus.isConnected)

            Text("Hold Prev, Random, or Next for an instant hard cut.")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
        }
        .padding(12)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(palette.bezel, lineWidth: 1)
        )
    }

    private var tuningSlidersCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("QUICK TUNING")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.secondaryText)

            sliderRow(
                label: "Beat Sensitivity",
                valueText: String(format: "%.2f×", beatSensitivityDraft),
                value: $beatSensitivityDraft,
                range: 0.2...3.0,
                step: 0.05
            ) { val in
                PlaybackPatchRequest(beatSensitivity: val)
            }

            sliderRow(
                label: "Preset Duration",
                valueText: String(format: "%.0fs", presetDurationDraft),
                value: $presetDurationDraft,
                range: 5...120,
                step: 1
            ) { val in
                PlaybackPatchRequest(presetDurationSec: val)
            }

            sliderRow(
                label: "Soft Cut Duration",
                valueText: String(format: "%.1fs", softCutDurationDraft),
                value: $softCutDurationDraft,
                range: 0.5...10.0,
                step: 0.5
            ) { val in
                PlaybackPatchRequest(softCutDurationSec: val)
            }
        }
        .padding(12)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(palette.bezel, lineWidth: 1)
        )
        .disabled(!manager.connectionStatus.isConnected)
        .opacity(manager.connectionStatus.isConnected ? 1.0 : 0.55)
    }

    private func sliderRow(
        label: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        makePatch: @escaping (Double) -> PlaybackPatchRequest
    ) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(label)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(palette.primaryText)
                Spacer()
                Text(valueText)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.accent)
            }
            Slider(value: value, in: range, step: step) { editing in
                isEditingSliders = editing
                if !editing {
                    sliderDebounceTask?.cancel()
                    let patch = makePatch(value.wrappedValue)
                    Task { await manager.patchPlayback(patch) }
                }
            }
            .onChange(of: value.wrappedValue) { _, newValue in
                guard isEditingSliders else { return }
                scheduleDebouncedPatch(makePatch(newValue))
            }
        }
    }

    private func scheduleDebouncedPatch(_ patch: PlaybackPatchRequest) {
        sliderDebounceTask?.cancel()
        sliderDebounceTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(120))
            } catch {
                return
            }
            await manager.patchPlayback(patch)
        }
    }

    private func syncSliderDraftsFromSnapshot() {
        guard let pb = manager.snapshot?.playback else { return }
        beatSensitivityDraft = pb.beatSensitivity
        presetDurationDraft = pb.presetDurationSec
        softCutDurationDraft = pb.softCutDurationSec
    }

    private func transportButton(
        icon: String,
        label: String,
        active: Bool,
        onTap: @escaping () -> Void,
        onLongPress: (() -> Void)? = nil
    ) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .foregroundStyle(active ? palette.accentForeground : palette.primaryText)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(active ? palette.accent : palette.controlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(active ? palette.accent : palette.bezel.opacity(0.6), lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .onTapGesture(perform: onTap)
                .onLongPressGesture(minimumDuration: 0.45) {
                    onLongPress?()
                }
            Text(label)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
    }

    private func lcdTag(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
            Text(text)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(color.opacity(0.15), in: Capsule())
    }

    private var connectionPill: some View {
        let color: Color = {
            switch manager.connectionStatus {
            case .connected: return palette.accent
            case .connecting, .reconnecting: return palette.warning
            case .unauthorized, .failed: return palette.danger
            case .disconnected: return palette.secondaryText
            }
        }()

        return HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(manager.connectionStatus.label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
    }

    private var hostSwitcherMenu: some View {
        Menu {
            ForEach(hostStore.hosts) { host in
                Button {
                    manager.switchHost(to: host.id)
                } label: {
                    if host.id == hostStore.activeHostId {
                        Label(host.serverName, systemImage: "checkmark")
                    } else {
                        Text(host.serverName)
                    }
                }
            }
        } label: {
            Image(systemName: "desktopcomputer")
        }
        .accessibilityLabel("Switch Mac Host")
    }

    private var unauthorizedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.trianglebadge.exclamationmark.fill")
                .foregroundStyle(palette.danger)
            Text("Access token was revoked on your Mac. Re-pair to reconnect.")
                .font(.caption)
                .foregroundStyle(palette.primaryText)
            Spacer()
            Button("Re-pair") {
                if let host = hostStore.activeHost {
                    let discovered = DiscoveredHost(
                        id: host.id,
                        serviceName: host.serverName,
                        serverId: host.id,
                        resolvedHost: host.host,
                        resolvedPort: host.port,
                        isResolving: false
                    )
                    onRequestPairing(.discovered(discovered))
                } else {
                    onRequestPairing(.manual)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(palette.danger)
            .controlSize(.small)
        }
        .padding(10)
        .background(palette.danger.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(palette.warning)
            Text(message)
                .font(.caption)
                .foregroundStyle(palette.primaryText)
                .lineLimit(2)
            Spacer()
            Button("Dismiss") { manager.lastError = nil }
                .font(.caption.weight(.semibold))
        }
        .padding(10)
        .background(palette.warning.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
    }
}
