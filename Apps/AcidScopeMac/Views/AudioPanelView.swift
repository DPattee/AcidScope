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

                // Core Audio Input Devices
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
                                controller.refreshAudioDevices()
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
}
