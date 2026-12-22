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
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var channelOffset: Int = 0
    @State private var ndiChannelOffset: Int = 0
    @State private var ndiGroupsDraft: String = ""
    @State private var ndiExtraIPsDraft: String = ""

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
        let count = activeInputChannelCount
        let pairCount = max(1, (count + 1) / 2)
        return (0..<pairCount).map { $0 * 2 }
    }

    private var activeNDIChannelCount: Int {
        guard controller.activeAudioSource.type == .ndi else { return 0 }
        return controller.activeAudioSource.channels ?? 0
    }

    private var availableNDIChannelOffsets: [Int] {
        let count = max(2, activeNDIChannelCount)
        let pairCount = max(1, (count + 1) / 2)
        return (0..<pairCount).map { $0 * 2 }
    }

    private func channelPairLabel(offset: Int, totalChannels: Int) -> String {
        if offset + 1 < totalChannels {
            return "Ch \(offset + 1)–\(offset + 2)"
        }
        return "Ch \(offset + 1)"
    }

    var body: some View {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Input Conditioning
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
                                    set: { val in
                                        controller.updateAudioSettings { current in
                                            AudioSettings(
                                                gainDb: val,
                                                agcEnabled: current.agcEnabled,
                                                isMuted: current.isMuted,
                                                bassSensitivity: current.bassSensitivity,
                                                midSensitivity: current.midSensitivity,
                                                trebleSensitivity: current.trebleSensitivity
                                            )
                                        }
                                    }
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
                                set: { val in
                                    controller.updateAudioSettings { current in
                                        AudioSettings(
                                            gainDb: current.gainDb,
                                            agcEnabled: val,
                                            isMuted: current.isMuted,
                                            bassSensitivity: current.bassSensitivity,
                                            midSensitivity: current.midSensitivity,
                                            trebleSensitivity: current.trebleSensitivity
                                        )
                                    }
                                }
                            ))
                            Toggle("Mute", isOn: Binding(
                                get: { controller.audioSettings.isMuted },
                                set: { val in
                                    controller.updateAudioSettings { current in
                                        AudioSettings(
                                            gainDb: current.gainDb,
                                            agcEnabled: current.agcEnabled,
                                            isMuted: val,
                                            bassSensitivity: current.bassSensitivity,
                                            midSensitivity: current.midSensitivity,
                                            trebleSensitivity: current.trebleSensitivity
                                        )
                                    }
                                }
                            ))

                            Spacer()

                            if hasCustomBandSensitivities {
                                Button("Reset Bands") {
                                    controller.updateAudioSettings { current in
                                        AudioSettings(
                                            gainDb: current.gainDb,
                                            agcEnabled: current.agcEnabled,
                                            isMuted: current.isMuted,
                                            bassSensitivity: 1.0,
                                            midSensitivity: 1.0,
                                            trebleSensitivity: 1.0
                                        )
                                    }
                                }
                                .controlSize(.mini)
                                .buttonStyle(.bordered)
                            }
                        }
                        .font(.caption)

                        VUMeterView(levels: controller.audioLevels, palette: palette, showBandMonitors: false)
                            .padding(.top, 4)

                        HStack(spacing: 12) {
                            bandMonitorControl(
                                label: "Bass",
                                level: controller.audioLevels.bass,
                                color: palette.vuLow,
                                sensitivity: Binding(
                                    get: { controller.audioSettings.bassSensitivity },
                                    set: { val in
                                        controller.updateAudioSettings { current in
                                            AudioSettings(
                                                gainDb: current.gainDb,
                                                agcEnabled: current.agcEnabled,
                                                isMuted: current.isMuted,
                                                bassSensitivity: val,
                                                midSensitivity: current.midSensitivity,
                                                trebleSensitivity: current.trebleSensitivity
                                            )
                                        }
                                    }
                                ),
                                palette: palette
                            )
                            bandMonitorControl(
                                label: "Mid",
                                level: controller.audioLevels.mid,
                                color: palette.vuMid,
                                sensitivity: Binding(
                                    get: { controller.audioSettings.midSensitivity },
                                    set: { val in
                                        controller.updateAudioSettings { current in
                                            AudioSettings(
                                                gainDb: current.gainDb,
                                                agcEnabled: current.agcEnabled,
                                                isMuted: current.isMuted,
                                                bassSensitivity: current.bassSensitivity,
                                                midSensitivity: val,
                                                trebleSensitivity: current.trebleSensitivity
                                            )
                                        }
                                    }
                                ),
                                palette: palette
                            )
                            bandMonitorControl(
                                label: "Treble",
                                level: controller.audioLevels.treble,
                                color: palette.tertiaryAccent,
                                sensitivity: Binding(
                                    get: { controller.audioSettings.trebleSensitivity },
                                    set: { val in
                                        controller.updateAudioSettings { current in
                                            AudioSettings(
                                                gainDb: current.gainDb,
                                                agcEnabled: current.agcEnabled,
                                                isMuted: current.isMuted,
                                                bassSensitivity: current.bassSensitivity,
                                                midSensitivity: current.midSensitivity,
                                                trebleSensitivity: val
                                            )
                                        }
                                    }
                                ),
                                palette: palette
                            )
                        }
                        .padding(.top, 2)
                    }
                    .padding(6)
                }

                VStack(alignment: .leading, spacing: 10) {
                    sourceTabBar(palette: palette)

                    switch effectiveSelectedTab {
                    case .systemAudio:
                        systemAudioSection(palette: palette)
                    case .runningApps:
                        runningAppsSection(palette: palette)
                    case .inputDevices:
                        inputDevicesSection(palette: palette)
                    case .ndiAudioSources:
                        ndiAudioSourcesSection(palette: palette)
                    }
                }

                // Non-blocking System Audio permission / silent-stream remediation banner
                if (controller.activeAudioSource.type == .systemTap || controller.activeAudioSource.type == .appTap)
                    && controller.audioPermissionStatus == .deniedOrSilent {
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
            ndiGroupsDraft = controller.ndiDiscoveryGroups ?? ""
            ndiExtraIPsDraft = controller.ndiDiscoveryExtraIPs ?? ""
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
        .onChange(of: controller.ndiDiscoveryGroups) { _, newValue in
            let next = newValue ?? ""
            if ndiGroupsDraft != next {
                ndiGroupsDraft = next
            }
        }
        .onChange(of: controller.ndiDiscoveryExtraIPs) { _, newValue in
            let next = newValue ?? ""
            if ndiExtraIPsDraft != next {
                ndiExtraIPsDraft = next
            }
        }
    }

    private var hasCustomBandSensitivities: Bool {
        abs(controller.audioSettings.bassSensitivity - 1.0) > 0.01
            || abs(controller.audioSettings.midSensitivity - 1.0) > 0.01
            || abs(controller.audioSettings.trebleSensitivity - 1.0) > 0.01
    }

    private func bandMonitorControl(
        label: String,
        level: Double,
        color: Color,
        sensitivity: Binding<Double>,
        palette: AcidScopePalette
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

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(palette.meterTrack)
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(color.opacity(0.9))
                        .frame(width: max(0, geo.size.width * min(max(level, 0), 1)))
                }
            }
            .frame(height: 6)

            Slider(value: sensitivity, in: 0.0...3.0, step: 0.1)
                .controlSize(.small)
                .tint(color)
                .accessibilityLabel("\(label) Sensitivity")
        }
        .frame(maxWidth: .infinity)
    }

    private func sourceTabBar(palette: AcidScopePalette) -> some View {
        HStack(spacing: 4) {
            ForEach(AudioSourceTab.allCases) { tab in
                let isSelected = effectiveSelectedTab == tab
                let isEnabled = isOptionEnabled(tab)
                Button {
                    selectedSourceTab = tab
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

    private func systemAudioSection(palette: AcidScopePalette) -> some View {
        GroupBox {
            let isSystemActive = controller.activeAudioSource.type == .systemTap
            Button {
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
                        statusBadgeView(for: controller.audioPermissionStatus, palette: palette)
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
            .padding(4)
        } label: {
            Label("System Audio", systemImage: "macwindow.badge.plus")
        }
    }

    private func runningAppsSection(palette: AcidScopePalette) -> some View {
        GroupBox {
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
                                appIcon(for: app.pid)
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
                                    statusBadgeView(for: controller.audioPermissionStatus, palette: palette)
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
            .padding(6)
        } label: {
            Label("Running Apps", systemImage: "app.connected.to.app.below.fill")
        }
    }

    private func inputDevicesSection(palette: AcidScopePalette) -> some View {
        GroupBox {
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
            .padding(6)
        } label: {
            Label("Input Devices", systemImage: "mic.fill")
        }
    }

    private func ndiAudioSourcesSection(palette: AcidScopePalette) -> some View {
        GroupBox {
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
                                    ndiStateBadgeView(
                                        for: controller.activeAudioSource.ndiConnectionState ?? .connecting,
                                        palette: palette
                                    )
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

                Divider()
                    .overlay(palette.bezel.opacity(0.6))

                DisclosureGroup("Discovery Settings") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Groups")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 72, alignment: .leading)
                            TextField("Default (public)", text: $ndiGroupsDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                        }
                        HStack {
                            Text("Extra IPs")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                                .frame(width: 72, alignment: .leading)
                            TextField("e.g. 192.168.1.50, 10.0.0.12", text: $ndiExtraIPsDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                        }
                        HStack {
                            Text("Comma-separated NDI groups or unicast host IPs.")
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryText)
                            Spacer()
                            Button("Apply") {
                                controller.updateNDIDiscovery(groups: ndiGroupsDraft, extraIPs: ndiExtraIPsDraft)
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.caption)
                .foregroundStyle(palette.secondaryText)
            }
            .padding(6)
        } label: {
            Label("NDI Audio", systemImage: "network")
        }
    }

    private func appIcon(for pid: Int32) -> Image {
        if let nsIcon = NSRunningApplication(processIdentifier: pid)?.icon {
            return Image(nsImage: nsIcon)
        }
        return Image(systemName: "app.fill")
    }

    private func statusBadgeView(for status: AudioPermissionStatus, palette: AcidScopePalette) -> some View {
        let color: Color = status == .deniedOrSilent ? palette.warning : palette.accent
        return Text(statusBadge(for: status))
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18))
            .foregroundStyle(color)
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }

    private func statusBadge(for status: AudioPermissionStatus) -> String {
        switch status {
        case .granted: return "LIVE"
        case .deniedOrSilent: return "SILENT"
        case .unavailable: return "UNAVAILABLE"
        case .unknown: return "ACTIVE"
        }
    }

    private func ndiStateBadgeView(for state: NDIConnectionState, palette: AcidScopePalette) -> some View {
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
        return Text(label)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18))
            .foregroundStyle(color)
            .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}
