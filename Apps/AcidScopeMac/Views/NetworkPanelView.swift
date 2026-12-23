import AcidScopeControl
import AcidScopeProtocol
import SwiftUI

struct NetworkPanelView: View {
    @Bindable var controller: AcidScopeAppController
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var ndiGroupsDraft: String = ""
    @State private var ndiExtraIPsDraft: String = ""

    private var ndiOutputBadge: (label: String, color: Color) {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )
        if !controller.ndiVideo.enabled {
            return ("OFF", palette.secondaryText)
        }
        if controller.ndiVideo.pauseWhenNoReceivers && controller.ndiVideo.receiverCount == 0 {
            return ("STANDBY", palette.warning)
        }
        return ("STREAMING", palette.accent)
    }

    var body: some View {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )
        let outputBadge = ndiOutputBadge

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text("Discovered LAN NDI Sources: \(controller.ndiSources.count)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                            Spacer()
                            Button("Refresh") {
                                controller.refreshNDISources()
                            }
                            .controlSize(.small)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text("NDI Output")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                                    .frame(width: 72, alignment: .leading)
                                if controller.ndiVideo.enabled {
                                    Text(controller.ndiVideo.streamName)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(palette.primaryText)
                                    Text(outputBadge.label)
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(outputBadge.color.opacity(0.18))
                                        .foregroundStyle(outputBadge.color)
                                        .clipShape(RoundedRectangle(cornerRadius: 3))
                                    Text("\(controller.ndiVideo.receiverCount) RX · ~\(String(format: "%.0f Mbps", controller.ndiEstimatedBandwidthMbps))")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(palette.secondaryText)
                                } else {
                                    Text("Off")
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryText)
                                }
                                Spacer()
                            }

                            HStack(spacing: 8) {
                                Text("NDI Input")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                                    .frame(width: 72, alignment: .leading)
                                if controller.activeAudioSource.type == .ndi {
                                    let state = controller.activeAudioSource.ndiConnectionState ?? .connecting
                                    let badge = ndiConnectionBadge(for: state, palette: palette)
                                    Text(controller.activeAudioSource.displayName)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(palette.primaryText)
                                        .lineLimit(1)
                                    Text(badge.label)
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(badge.color.opacity(0.18))
                                        .foregroundStyle(badge.color)
                                        .clipShape(RoundedRectangle(cornerRadius: 3))
                                } else {
                                    Text("Not connected")
                                        .font(.caption)
                                        .foregroundStyle(palette.secondaryText)
                                }
                                Spacer()
                            }
                        }

                        Divider()
                            .overlay(palette.bezel.opacity(0.6))

                        VStack(alignment: .leading, spacing: 6) {
                            Text("Discovery Settings")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.primaryText)

                            HStack {
                                Text("Groups")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                                    .frame(width: 72, alignment: .leading)
                                TextField("Default (public)", text: $ndiGroupsDraft)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption)
                                    .onSubmit {
                                        controller.updateNDIDiscovery(groups: ndiGroupsDraft, extraIPs: ndiExtraIPsDraft)
                                    }
                            }

                            HStack {
                                Text("Extra IPs")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryText)
                                    .frame(width: 72, alignment: .leading)
                                TextField("e.g. 192.168.1.50, 10.0.0.12", text: $ndiExtraIPsDraft)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption)
                                    .onSubmit {
                                        controller.updateNDIDiscovery(groups: ndiGroupsDraft, extraIPs: ndiExtraIPsDraft)
                                    }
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
                    }
                    .padding(6)
                } label: {
                    Label("NDI Network", systemImage: "network")
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("LAN REST & WebSocket Control")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.primaryText)
                            Text("COMING SOON")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(palette.secondaryAccent.opacity(0.18))
                                .foregroundStyle(palette.secondaryAccent)
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                            Spacer()
                        }

                        Text("Control AcidScope over your local network from the CLI and iOS Companion app with Bonjour (_acidscope._tcp) discovery and PIN/QR pairing.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryText)
                    }
                    .padding(6)
                } label: {
                    Label("Remote Control API", systemImage: "antenna.radiowaves.left.and.right")
                }
            }
            .padding(14)
        }
        .groupBoxStyle(AcidScopeGroupBoxStyle(palette: palette))
        .tint(palette.accent)
        .onAppear {
            ndiGroupsDraft = controller.ndiDiscoveryGroups ?? ""
            ndiExtraIPsDraft = controller.ndiDiscoveryExtraIPs ?? ""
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

    private func ndiConnectionBadge(for state: NDIConnectionState, palette: AcidScopePalette) -> (label: String, color: Color) {
        switch state {
        case .connected:
            return ("CONNECTED", palette.accent)
        case .connecting:
            return ("CONNECTING", palette.secondaryAccent)
        case .reconnecting:
            return ("RECONNECTING", palette.warning)
        case .disconnected:
            return ("DISCONNECTED", palette.secondaryText)
        }
    }
}
