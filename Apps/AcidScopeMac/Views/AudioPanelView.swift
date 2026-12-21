import AcidScopeControl
import AcidScopeProtocol
import AppKit
import SwiftUI

struct AudioPanelView: View {
    @Bindable var controller: AcidScopeAppController
    @State private var channelOffset: Int = 0

    var body: some View {
        let accent = AcidScopeTheme.accent(for: controller.themeMode)

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // Non-blocking System Audio permission / silent-stream remediation banner
                if (controller.activeAudioSource.type == .systemTap || controller.activeAudioSource.type == .appTap)
                    && controller.audioPermissionStatus == .deniedOrSilent {
                    HStack(spacing: 10) {
                        Image(systemName: "speaker.slash.fill")
                            .foregroundStyle(AcidScopeTheme.amber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("System Audio Tap is Silent")
                                .font(.system(size: 12, weight: .bold))
                            Text("macOS may be blocking System Audio Recording for AcidScope. Allow access in Privacy & Security → Screen & System Audio Recording, then click Retry Tap (or restart AcidScope if macOS requires relaunch).")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        HStack(spacing: 6) {
                            Button("Retry Tap") {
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
                            .tint(AcidScopeTheme.amber)
                            .foregroundStyle(.black)
                        }
                    }
                    .padding(10)
                    .background(AcidScopeTheme.amber.opacity(0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(AcidScopeTheme.amber.opacity(0.5), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                }

                // Input Conditioning
                GroupBox("Audio Conditioning") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Input Gain")
                                .font(.caption)
                                .frame(width: 90, alignment: .leading)
                            Slider(
                                value: Binding(
                                    get: { controller.audioSettings.gainDb },
                                    set: { val in
                                        controller.updateAudioSettings(
                                            AudioSettings(
                                                gainDb: val,
                                                agcEnabled: controller.audioSettings.agcEnabled,
                                                isMuted: controller.audioSettings.isMuted
                                            )
                                        )
                                    }
                                ),
                                in: -24...24
                            )
                            Text(String(format: "%+.1f dB", controller.audioSettings.gainDb))
                                .font(.system(size: 11, design: .monospaced))
                                .frame(width: 64, alignment: .trailing)
                        }

                        HStack(spacing: 16) {
                            Toggle("Auto-Gain Control (AGC)", isOn: Binding(
                                get: { controller.audioSettings.agcEnabled },
                                set: { val in
                                    controller.updateAudioSettings(
                                        AudioSettings(
                                            gainDb: controller.audioSettings.gainDb,
                                            agcEnabled: val,
                                            isMuted: controller.audioSettings.isMuted
                                        )
                                    )
                                }
                            ))
                            Toggle("Mute Feed", isOn: Binding(
                                get: { controller.audioSettings.isMuted },
                                set: { val in
                                    controller.updateAudioSettings(
                                        AudioSettings(
                                            gainDb: controller.audioSettings.gainDb,
                                            agcEnabled: controller.audioSettings.agcEnabled,
                                            isMuted: val
                                        )
                                    )
                                }
                            ))
                        }
                        .font(.caption)

                        VUMeterView(levels: controller.audioLevels, themeMode: controller.themeMode)
                            .padding(.top, 4)
                    }
                    .padding(6)
                }

                // Section 1: System Audio Process Tap
                GroupBox {
                    let isSystemActive = controller.activeAudioSource.type == .systemTap
                    Button {
                        controller.selectSystemAudioTap()
                    } label: {
                        HStack {
                            Image(systemName: isSystemActive ? "checkmark.circle.fill" : "speaker.wave.3.fill")
                                .foregroundStyle(isSystemActive ? accent : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("All System Audio (Process Tap)")
                                    .font(.system(size: 12, weight: isSystemActive ? .semibold : .regular))
                                Text("Captures macOS output directly — excludes AcidScope, no virtual audio driver required.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if isSystemActive {
                                statusBadgeView(for: controller.audioPermissionStatus, accent: accent)
                            }
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(isSystemActive ? accent.opacity(0.14) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                    .padding(4)
                } label: {
                    Label("System Audio", systemImage: "macwindow.badge.plus")
                }

                // Section 2: Running Apps (Per-App Process Tap)
                GroupBox {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Capture a single application's audio mixdown")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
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
                                .foregroundStyle(.secondary)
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
                                            Text(app.bundleId ?? "PID \(app.pid)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if isActive {
                                            statusBadgeView(for: controller.audioPermissionStatus, accent: accent)
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(accent)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                    .padding(.horizontal, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5)
                                            .fill(isActive ? accent.opacity(0.14) : Color.clear)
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

                // Section 3: Core Audio Input Devices
                GroupBox {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Channel Pair Offset:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("", selection: $channelOffset) {
                                Text("Ch 1–2").tag(0)
                                Text("Ch 3–4").tag(2)
                                Text("Ch 5–6").tag(4)
                                Text("Ch 7–8").tag(6)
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

                        if controller.audioDevices.isEmpty {
                            Text("No audio input devices detected.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(controller.audioDevices) { device in
                                let isActive = controller.activeAudioSource.type == .inputDevice
                                    && controller.activeAudioSource.identifier == device.uid
                                Button {
                                    controller.selectInputDevice(uid: device.uid, channelOffset: channelOffset)
                                } label: {
                                    HStack {
                                        Image(systemName: isActive ? "checkmark.circle.fill" : "mic")
                                            .foregroundStyle(isActive ? accent : .secondary)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(device.name)
                                                .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                                            Text("\(device.channelCount) ch · \(Int(device.sampleRate)) Hz\(device.isDefault ? " · Default" : "")")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                    }
                                    .padding(.vertical, 4)
                                    .padding(.horizontal, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5)
                                            .fill(isActive ? accent.opacity(0.14) : Color.clear)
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
            .padding(14)
        }
    }

    private func appIcon(for pid: Int32) -> Image {
        if let nsIcon = NSRunningApplication(processIdentifier: pid)?.icon {
            return Image(nsImage: nsIcon)
        }
        return Image(systemName: "app.fill")
    }

    private func statusBadgeView(for status: AudioPermissionStatus, accent: Color) -> some View {
        let color: Color = status == .deniedOrSilent ? AcidScopeTheme.amber : accent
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
}
