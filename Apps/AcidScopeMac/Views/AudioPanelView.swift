import AcidScopeControl
import AcidScopeProtocol
import AppKit
import SwiftUI

enum AudioSourceTab: String, CaseIterable, Identifiable, Hashable, Sendable {
    case systemAudio = "System Audio"
    case runningApps = "Running Apps"
    case inputDevices = "Input Devices"
    case ndiAudioSources = "NDI Audio Sources"

    var id: String { rawValue }
    var title: String { rawValue }

    var icon: String {
        switch self {
        case .systemAudio: return "macwindow.badge.plus"
        case .runningApps: return "app.connected.to.app.below.fill"
        case .inputDevices: return "mic.fill"
        case .ndiAudioSources: return "network"
        }
    }

    var sourceType: AudioSourceType {
        switch self {
        case .systemAudio: return .systemTap
        case .runningApps: return .appTap
        case .inputDevices: return .inputDevice
        case .ndiAudioSources: return .ndi
        }
    }

    static func from(activeSource: ActiveAudioSource) -> AudioSourceTab? {
        guard activeSource.displayName != "Stopped" else { return nil }
        switch activeSource.type {
        case .systemTap: return .systemAudio
        case .appTap: return .runningApps
        case .inputDevice: return .inputDevices
        case .ndi: return .ndiAudioSources
        }
    }
}

struct AudioPanelView: View {
    @Bindable var controller: AcidScopeAppController
    @Binding var selectedSourceTab: AudioSourceTab?
    @Environment(\.acidScopePalette) private var palette
    @State private var channelOffset: Int = 0
    @State private var ndiChannelOffset: Int = 0
    @State private var appIconCache: [Int32: NSImage] = [:]

    private var effectiveSelectedTab: AudioSourceTab {
        selectedSourceTab
            ?? AudioSourceTab.from(activeSource: controller.activeAudioSource)
            ?? .systemAudio
    }

    private func isOptionEnabled(_ tab: AudioSourceTab) -> Bool {
        AudioSourceTab.from(activeSource: controller.activeAudioSource) == tab
    }

    private var activeInputChannelCount: Int {
        if controller.activeAudioSource.type == .inputDevice,
           let id = controller.activeAudioSource.identifier,
           let device = controller.audioDevices.first(where: { $0.uid == id }) {
            return max(2, device.channelCount)
        }
        return max(2, controller.audioDevices.map(\.channelCount).max() ?? 2)
    }

    private var availableChannelOffsets: [Int] {
        let pairCount = max(1, (activeInputChannelCount + 1) / 2)
        return (0..<pairCount).map { $0 * 2 }
    }

    private var activeNDIChannelCount: Int {
        guard controller.activeAudioSource.type == .ndi else { return 0 }
        return controller.activeAudioSource.channels ?? 0
    }

    private var availableNDIChannelOffsets: [Int] {
        let pairCount = max(1, (max(2, activeNDIChannelCount) + 1) / 2)
        return (0..<pairCount).map { $0 * 2 }
    }

    private func channelPairLabel(offset: Int, totalChannels: Int) -> String {
        if offset + 1 < totalChannels {
            return "Ch \(offset + 1)–\(offset + 2)"
        }
        return "Ch \(offset + 1)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Input Conditioning (isolated from 15 Hz telemetry ticks)
                GroupBox("Audio Filters") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Input Gain")
                                .font(.caption)
                                .foregroundStyle(palette.primaryText)
                                .frame(width: 90, alignment: .leading)
                            Slider(
                                value: Binding(
                                    get: { controller.audioSettings.gainDb },
                                    set: { val in controller.mutateAudioSettings { $0.gainDb = val } }
                                ),
                                in: -24...24
                            )
                            Text(String(format: "%+.1f dB", controller.audioSettings.gainDb))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.primaryText)
                                .frame(width: 64, alignment: .trailing)
                        }

                        HStack(spacing: 16) {
                            Toggle("Auto-Gain Control (AGC)", isOn: Binding(
                                get: { controller.audioSettings.agcEnabled },
                                set: { val in controller.mutateAudioSettings { $0.agcEnabled = val } }
                            ))
                            Toggle("Mute", isOn: Binding(
                                get: { controller.audioSettings.isMuted },
                                set: { val in controller.mutateAudioSettings { $0.isMuted = val } }
                            ))

                            Spacer()

                            Button("Reset Bands") {
                                controller.mutateAudioSettings {
                                    $0.bassSensitivity = 1.0
                                    $0.midSensitivity = 1.0
                                    $0.trebleSensitivity = 1.0
                                }
                            }
                            .controlSize(.mini)
                            .buttonStyle(.bordered)
                            .opacity(hasCustomBandSensitivities ? 1 : 0)
                            .disabled(!hasCustomBandSensitivities)
                            .allowsHitTesting(hasCustomBandSensitivities)
                            .accessibilityHidden(!hasCustomBandSensitivities)
                        }
                        .font(.caption)

                        // Isolated 15 Hz L/R VU meter leaf view
                        AudioPanelVUMeterLeaf(telemetry: controller.telemetry, palette: palette)
                            .padding(.top, 4)

                        HStack(spacing: 12) {
                            bandMonitorControl(
                                label: "Bass",
                                band: .bass,
                                color: palette.vuLow,
                                sensitivity: Binding(
                                    get: { controller.audioSettings.bassSensitivity },
                                    set: { val in controller.mutateAudioSettings { $0.bassSensitivity = val } }
                                )
                            )
                            bandMonitorControl(
                                label: "Mid",
                                band: .mid,
                                color: palette.vuMid,
                                sensitivity: Binding(
                                    get: { controller.audioSettings.midSensitivity },
                                    set: { val in controller.mutateAudioSettings { $0.midSensitivity = val } }
                                )
                            )
                            bandMonitorControl(
                                label: "Treble",
                                band: .treble,
                                color: palette.tertiaryAccent,
                                sensitivity: Binding(
                                    get: { controller.audioSettings.trebleSensitivity },
                                    set: { val in controller.mutateAudioSettings { $0.trebleSensitivity = val } }
                                )
                            )
                        }
                        .padding(.top, 2)

                        Text("Gain, AGC, and band sliders affect visualizer reactivity only; NDI audio output stays clean (respects Mute).")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .padding(.top, 2)
                    }
                    .padding(6)
                }

                AcidScopeTabbedBox(
                    tabs: AudioSourceTab.allCases,
                    selectedTab: effectiveSelectedTab,
                    palette: palette,
                    onSelect: { selectedSourceTab = $0 }
                ) { tab, isSelected in
                    let isEnabled = isOptionEnabled(tab)
                    let showSilentIcon = tab == .systemAudio && isEnabled && isSystemAudioSilentWarningVisible
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        Text(tab.title)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if isEnabled {
                            Image(systemName: showSilentIcon ? "speaker.slash.fill" : "checkmark.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(showSilentIcon ? palette.warning : palette.accent)
                                .accessibilityLabel(showSilentIcon ? "Silent" : "Enabled")
                        }
                    }
                } content: {
                    switch effectiveSelectedTab {
                    case .systemAudio:
                        systemAudioSection
                    case .runningApps:
                        runningAppsSection
                    case .inputDevices:
                        inputDevicesSection
                    case .ndiAudioSources:
                        ndiAudioSourcesSection
                    }
                }

                // Non-blocking System Audio permission / silent-stream remediation banner
                if isSystemAudioSilentWarningVisible {
                    HStack(spacing: 10) {
                        Image(systemName: "speaker.slash.fill")
                            .foregroundStyle(palette.warning)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("System Audio is Silent")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(palette.primaryText)
                            Text("No applications are currently playing sound, or macOS may be blocking System Audio for AcidScope. If audio is playing, allow access in Privacy & Security → Screen & System Audio Recording, then click Retry (or restart AcidScope if macOS requires relaunch).")
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText)
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            Button("Retry") {
                                if controller.activeAudioSource.type == .appTap,
                                   let id = controller.activeAudioSource.identifier {
                                    controller.selectAppAudioTap(bundleIdOrPid: id, displayName: controller.activeAudioSource.displayName)
                                } else {
                                    controller.selectSystemAudioTap()
                                }
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                            Button("Open Settings") {
                                controller.openAudioCapturePrivacySettings()
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                            .tint(palette.warning)
                            .foregroundStyle(palette.warningForeground)
                        }
                    }
                    .padding(10)
                    .background(palette.warning.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(palette.warning.opacity(0.5), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(14)
        }
        .groupBoxStyle(AcidScopeGroupBoxStyle(palette: palette))
        .tint(palette.accent)
        .onAppear {
            if controller.activeAudioSource.type == .inputDevice {
                channelOffset = controller.activeAudioSource.channelOffset
            } else if controller.activeAudioSource.type == .ndi {
                ndiChannelOffset = controller.activeAudioSource.channelOffset
            }
            refreshAppIconCache(for: controller.runningAudioApps)
        }
        .onChange(of: controller.runningAudioApps) { _, newApps in
            refreshAppIconCache(for: newApps)
        }
        .onChange(of: controller.activeAudioSource.channelOffset) { _, newOffset in
            if controller.activeAudioSource.type == .inputDevice && channelOffset != newOffset {
                channelOffset = newOffset
            } else if controller.activeAudioSource.type == .ndi && ndiChannelOffset != newOffset {
                ndiChannelOffset = newOffset
            }
        }
        .onChange(of: controller.activeAudioSource.type) { _, newType in
            if newType == .ndi {
                ndiChannelOffset = controller.activeAudioSource.channelOffset
            } else if newType == .inputDevice {
                channelOffset = controller.activeAudioSource.channelOffset
            }
        }
        .onChange(of: channelOffset) { _, newOffset in
            if controller.activeAudioSource.type == .inputDevice,
               controller.activeAudioSource.displayName != "Stopped",
               newOffset != controller.activeAudioSource.channelOffset {
                controller.selectInputDevice(uid: controller.activeAudioSource.identifier, channelOffset: newOffset)
            }
        }
        .onChange(of: ndiChannelOffset) { _, newOffset in
            if controller.activeAudioSource.type == .ndi,
               let sourceName = controller.activeAudioSource.identifier,
               !sourceName.isEmpty,
               newOffset != controller.activeAudioSource.channelOffset {
                let url = controller.ndiSources.first(where: { $0.name == sourceName })?.urlAddress
                controller.selectNDIAudioSource(name: sourceName, urlAddress: url, channelOffset: newOffset)
            }
        }
        .onChange(of: activeInputChannelCount) { _, newCount in
            if channelOffset >= newCount {
                channelOffset = 0
            }
        }
        .onChange(of: activeNDIChannelCount) { _, newCount in
            if newCount > 0 && ndiChannelOffset >= newCount {
                ndiChannelOffset = 0
            }
        }
    }

    private var hasCustomBandSensitivities: Bool {
        abs(controller.audioSettings.bassSensitivity - 1.0) > 0.01
            || abs(controller.audioSettings.midSensitivity - 1.0) > 0.01
            || abs(controller.audioSettings.trebleSensitivity - 1.0) > 0.01
    }

    private var isSystemAudioSilentWarningVisible: Bool {
        (controller.activeAudioSource.type == .systemTap || controller.activeAudioSource.type == .appTap)
            && controller.audioPermissionStatus == .deniedOrSilent
    }

    private func bandMonitorControl(
        label: String,
        band: AudioBandLevelBar.Band,
        color: Color,
        sensitivity: Binding<Double>
    ) -> some View {
        let isCustom = abs(sensitivity.wrappedValue - 1.0) > 0.01
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                Text(String(format: "%.1f×", sensitivity.wrappedValue))
                    .font(.system(size: 10, weight: isCustom ? .semibold : .regular, design: .monospaced))
                    .foregroundStyle(isCustom ? color : palette.secondaryText)
                    .onTapGesture(count: 2) {
                        sensitivity.wrappedValue = 1.0
                    }
                    .help("Double-click to reset to 1.0×")
            }

            // Isolated 15 Hz Canvas level bar leaf view (keeps Slider outside 15 Hz invalidation)
            AudioBandLevelBar(
                telemetry: controller.telemetry,
                band: band,
                color: color,
                trackColor: palette.meterTrack
            )

            Slider(value: sensitivity, in: 0.0...3.0, step: 0.1)
                .controlSize(.small)
                .tint(color)
                .accessibilityLabel("\(label) Sensitivity")
        }
        .frame(maxWidth: .infinity)
    }

    private var systemAudioSection: some View {
        let isSystemActive = controller.activeAudioSource.type == .systemTap
        return Button {
            controller.selectSystemAudioTap()
        } label: {
            HStack {
                Image(systemName: isSystemActive ? "checkmark.circle.fill" : "speaker.wave.3.fill")
                    .foregroundStyle(isSystemActive ? palette.accent : palette.secondaryText)
                VStack(alignment: .leading, spacing: 2) {
                    Text("All System Audio")
                        .font(.system(size: 12, weight: isSystemActive ? .semibold : .regular))
                        .foregroundStyle(palette.primaryText)
                    Text("Captures all audio")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                if isSystemActive {
                    statusBadgeView(for: controller.audioPermissionStatus)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(isSystemActive ? palette.accent.opacity(0.14) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    private var runningAppsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Capture a single application's audio")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                Button("Refresh") {
                    controller.refreshAudioSources()
                }
                .controlSize(.small)
            }
            .padding(.bottom, 2)

            if controller.runningAudioApps.isEmpty {
                Text("No active audio applications detected.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .padding(.vertical, 4)
            } else {
                ForEach(controller.runningAudioApps) { app in
                    let key = app.bundleId ?? String(app.pid)
                    let isActive = controller.activeAudioSource.type == .appTap
                        && controller.activeAudioSource.identifier == key
                    Button {
                        controller.selectAppAudioTap(bundleIdOrPid: key, displayName: app.name)
                    } label: {
                        HStack(spacing: 8) {
                            cachedAppIcon(for: app.pid)
                                .resizable()
                                .frame(width: 18, height: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.name)
                                    .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                                    .foregroundStyle(palette.primaryText)
                                Text(app.bundleId ?? "PID \(app.pid)")
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                            if isActive {
                                statusBadgeView(for: controller.audioPermissionStatus)
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(palette.accent)
                            }
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(isActive ? palette.accent.opacity(0.14) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var inputDevicesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Channel Pair:")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                let totalChannels = activeInputChannelCount
                Picker("", selection: $channelOffset) {
                    ForEach(availableChannelOffsets, id: \.self) { offset in
                        Text(channelPairLabel(offset: offset, totalChannels: totalChannels)).tag(offset)
                    }
                }
                .frame(width: 110)
                .controlSize(.small)
                Spacer()
                Button("Refresh") {
                    controller.refreshAudioSources()
                }
                .controlSize(.small)
            }

            Divider()
                .overlay(palette.bezel.opacity(0.6))

            if controller.audioDevices.isEmpty {
                Text("No audio input devices detected.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(controller.audioDevices) { device in
                    let isActive = controller.activeAudioSource.type == .inputDevice
                        && controller.activeAudioSource.identifier == device.uid
                    Button {
                        let clampedOffset = channelOffset < device.channelCount ? channelOffset : 0
                        if channelOffset != clampedOffset {
                            channelOffset = clampedOffset
                        }
                        controller.selectInputDevice(uid: device.uid, channelOffset: clampedOffset)
                    } label: {
                        HStack {
                            Image(systemName: isActive ? "checkmark.circle.fill" : "mic")
                                .foregroundStyle(isActive ? palette.accent : palette.secondaryText)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(device.name)
                                    .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                                    .foregroundStyle(palette.primaryText)
                                Text("\(device.channelCount) ch · \(Int(device.sampleRate)) Hz\(device.isDefault ? " · Default" : "")")
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryText)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(isActive ? palette.accent.opacity(0.14) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var ndiAudioSourcesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Receive audio over local network via NDI")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                Button("Refresh") {
                    controller.refreshNDISources()
                }
                .controlSize(.small)
            }
            .padding(.bottom, 2)

            if controller.activeAudioSource.type == .ndi && activeNDIChannelCount > 2 {
                HStack {
                    Text("Channel Pair:")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                    let totalChannels = activeNDIChannelCount
                    Picker("", selection: $ndiChannelOffset) {
                        ForEach(availableNDIChannelOffsets, id: \.self) { offset in
                            Text(channelPairLabel(offset: offset, totalChannels: totalChannels)).tag(offset)
                        }
                    }
                    .frame(width: 110)
                    .controlSize(.small)
                    Spacer()
                }
            }

            if controller.ndiSources.isEmpty {
                Text("Searching for NDI sources on the local network…")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryText)
                    .padding(.vertical, 4)
            } else {
                ForEach(controller.ndiSources) { source in
                    let isActive = controller.activeAudioSource.type == .ndi
                        && controller.activeAudioSource.identifier == source.name
                    let isSelf = controller.ndiActiveSourceName == source.name
                    Button {
                        let requestedOffset = isActive ? ndiChannelOffset : 0
                        controller.selectNDIAudioSource(name: source.name, urlAddress: source.urlAddress, channelOffset: requestedOffset)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: isActive ? "checkmark.circle.fill" : "dot.radiowaves.left.and.right")
                                .foregroundStyle(isActive ? palette.accent : palette.secondaryText)
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(source.name)
                                        .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                                        .foregroundStyle(palette.primaryText)
                                    if isSelf {
                                        Text("(This Mac)")
                                            .font(.caption2)
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                }
                                if isActive,
                                   let sr = controller.activeAudioSource.sampleRate,
                                   let ch = controller.activeAudioSource.channels {
                                    Text("\(ch) ch · \(Int(sr.rounded())) Hz")
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryText)
                                } else if let url = source.urlAddress, !url.isEmpty {
                                    Text(url)
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryText)
                                }
                            }
                            Spacer()
                            if isActive {
                                ndiStateBadgeView(for: controller.activeAudioSource.ndiConnectionState ?? .connecting)
                            }
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(isActive ? palette.accent.opacity(0.14) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func refreshAppIconCache(for apps: [RunningAudioApp]) {
        let livePIDs = Set(apps.map(\.pid))
        var nextCache = appIconCache.filter { livePIDs.contains($0.key) }
        for app in apps where nextCache[app.pid] == nil {
            if let icon = NSRunningApplication(processIdentifier: app.pid)?.icon {
                nextCache[app.pid] = icon
            }
        }
        appIconCache = nextCache
    }

    private func cachedAppIcon(for pid: Int32) -> Image {
        if let nsIcon = appIconCache[pid] {
            return Image(nsImage: nsIcon)
        }
        return Image(systemName: "app.fill")
    }

    private func statusBadgeView(for status: AudioPermissionStatus) -> some View {
        let color: Color = status == .deniedOrSilent ? palette.warning : palette.accent
        let label: String
        switch status {
        case .granted: label = "LIVE"
        case .deniedOrSilent: label = "SILENT"
        case .unavailable: label = "UNAVAILABLE"
        case .unknown: label = "ACTIVE"
        }
        return AcidScopeStatusBadge(label: label, color: color)
    }

    private func ndiStateBadgeView(for state: NDIConnectionState) -> some View {
        let color: Color
        let label: String
        switch state {
        case .connected:
            color = palette.accent
            label = "CONNECTED"
        case .connecting:
            color = palette.secondaryAccent
            label = "CONNECTING"
        case .reconnecting:
            color = palette.warning
            label = "RECONNECTING"
        case .disconnected:
            color = palette.secondaryText
            label = "DISCONNECTED"
        }
        return AcidScopeStatusBadge(label: label, color: color)
    }
}

/// Isolated 15 Hz leaf view so `AudioPanelView.body` never re-evaluates on audio meter ticks.
private struct AudioPanelVUMeterLeaf: View {
    let telemetry: TelemetryStore
    let palette: AcidScopePalette

    var body: some View {
        VUMeterView(levels: telemetry.audioLevels, palette: palette, showBandMonitors: false)
    }
}

/// Isolated 15 Hz Canvas-rendered frequency band bar leaf view.
private struct AudioBandLevelBar: View {
    enum Band { case bass, mid, treble }

    let telemetry: TelemetryStore
    let band: Band
    let color: Color
    let trackColor: Color

    private var value: Double {
        switch band {
        case .bass: return telemetry.audioLevels.bass
        case .mid: return telemetry.audioLevels.mid
        case .treble: return telemetry.audioLevels.treble
        }
    }

    var body: some View {
        let clamped = min(max(value, 0), 1)
        Canvas { context, size in
            let fullRect = CGRect(origin: .zero, size: size)
            context.fill(Path(roundedRect: fullRect, cornerRadius: 1.5), with: .color(trackColor))
            let fillW = size.width * clamped
            if fillW > 0.5 {
                let fillRect = CGRect(x: 0, y: 0, width: fillW, height: size.height)
                context.fill(Path(roundedRect: fillRect, cornerRadius: 1.5), with: .color(color.opacity(0.9)))
            }
        }
        .frame(height: 6)
    }
}
