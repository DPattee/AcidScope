import AcidScopeProtocol
import SwiftUI

struct HostPickerView: View {
    let manager: RemoteConnectionManager
    let hostStore: PairedHostStore
    let browser: BonjourHostBrowser
    let settings: RemoteSettingsStore
    let onRequestPairing: (PairingInitialTarget) -> Void
    let onRequestQRScanner: () -> Void

    @Environment(\.colorScheme) private var systemColorScheme

    private var palette: AcidScopeiOSPalette {
        AcidScopeiOSTheme.palette(
            for: settings.themeMode,
            appearance: settings.appearanceMode,
            system: systemColorScheme
        )
    }

    private var appVersionText: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "AcidScope Remote v\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            List {
                if let activeHost = hostStore.activeHost {
                    Section("Active Connection") {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(activeHost.serverName)
                                    .font(.headline)
                                Spacer()
                                Text(manager.connectionStatus.label)
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundStyle(statusColor)
                            }
                            Text(activeHost.displayAddress)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }

                        if manager.connectionStatus == .unauthorized {
                            Button("Re-pair \(activeHost.serverName)") {
                                let target = DiscoveredHost(
                                    id: activeHost.id,
                                    serviceName: activeHost.serverName,
                                    serverId: activeHost.id,
                                    resolvedHost: activeHost.host,
                                    resolvedPort: activeHost.port,
                                    isResolving: false
                                )
                                onRequestPairing(.discovered(target))
                            }
                            .foregroundStyle(palette.danger)
                        } else if manager.connectionStatus.isConnected {
                            Button("Disconnect") {
                                manager.disconnect()
                            }
                            .foregroundStyle(palette.secondaryText)
                        } else {
                            Button("Reconnect") {
                                manager.connectToActiveHost()
                            }
                            .foregroundStyle(palette.accent)
                        }
                    }
                }

                Section("Paired Macs") {
                    if hostStore.hosts.isEmpty {
                        Text("No Macs paired yet.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(hostStore.hosts) { host in
                            pairedHostRow(host)
                        }
                        .onDelete { indexSet in
                            for index in indexSet {
                                let removed = hostStore.hosts[index]
                                let wasActive = removed.id == hostStore.activeHostId
                                hostStore.removeHost(id: removed.id)
                                if wasActive {
                                    manager.connectToActiveHost()
                                }
                            }
                        }
                    }
                }

                Section {
                    if let browserError = browser.browserError {
                        Label(browserError, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(palette.warning)
                    }

                    if browser.discoveredHosts.isEmpty {
                        HStack(spacing: 10) {
                            if browser.isSearching {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text(browser.isSearching ? "Scanning for AcidScope Macs…" : "No AcidScope Macs found on LAN.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(browser.discoveredHosts) { discovered in
                            discoveredHostRow(discovered)
                        }
                    }
                } header: {
                    HStack {
                        Text("Discovered on LAN")
                        Spacer()
                        Button {
                            browser.refresh()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption.weight(.bold))
                        }
                        .accessibilityLabel("Refresh LAN Discovery")
                    }
                }

                Section("Add or Pair a Mac") {
                    Button {
                        onRequestQRScanner()
                    } label: {
                        Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                    }

                    Button {
                        onRequestPairing(.manual)
                    } label: {
                        Label("Add Host Manually (IP / Tailscale)", systemImage: "plus.circle")
                    }
                }

                Section("Appearance & Preferences") {
                    Picker("Theme", selection: Binding(
                        get: { settings.themeMode },
                        set: { settings.themeMode = $0 }
                    )) {
                        ForEach(RemoteThemeMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }

                    Picker("Appearance", selection: Binding(
                        get: { settings.appearanceMode },
                        set: { settings.appearanceMode = $0 }
                    )) {
                        ForEach(RemoteAppearanceMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }

                    Toggle("Haptic Feedback", isOn: Binding(
                        get: { settings.hapticsEnabled },
                        set: { settings.hapticsEnabled = $0 }
                    ))

                    Toggle("Live Preview", isOn: Binding(
                        get: { settings.previewEnabled },
                        set: {
                            settings.previewEnabled = $0
                            manager.updatePreviewPollingSettings()
                        }
                    ))

                    Picker("Preview Refresh Rate", selection: Binding(
                        get: { settings.previewRefreshRate },
                        set: {
                            settings.previewRefreshRate = $0
                            manager.updatePreviewPollingSettings()
                        }
                    )) {
                        ForEach(PreviewRefreshRate.allCases) { rate in
                            Text(rate.title).tag(rate)
                        }
                    }
                    .disabled(!settings.previewEnabled)
                }

                Section {
                    HStack {
                        Spacer()
                        Text(appVersionText)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
                .listRowBackground(Color.clear)
            }
            .navigationTitle("Hosts & Settings")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func pairedHostRow(_ host: PairedHost) -> some View {
        let isActive = host.id == hostStore.activeHostId
        let isOnline = browser.isHostOnline(serverId: host.id, host: host.host)

        return Button {
            manager.switchHost(to: host.id)
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(isOnline ? palette.accent : palette.secondaryText.opacity(0.45))
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 2) {
                    Text(host.serverName)
                        .font(.subheadline.weight(isActive ? .bold : .medium))
                        .foregroundStyle(palette.primaryText)
                    Text(host.displayAddress + (host.isManual ? " · Manual" : ""))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(palette.accent)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func discoveredHostRow(_ discovered: DiscoveredHost) -> some View {
        let pairedMatch = hostStore.hosts.first { host in
            if let serverId = discovered.serverId {
                return host.id == serverId
            }
            return false
        }

        return Button {
            if let pairedMatch {
                manager.switchHost(to: pairedMatch.id)
            } else {
                onRequestPairing(.discovered(discovered))
            }
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(discovered.resolvedHost != nil ? palette.accent : palette.warning)
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 2) {
                    Text(discovered.serviceName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.primaryText)

                    if let address = discovered.displayAddress {
                        Text(address)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    } else if discovered.isResolving {
                        Text("Resolving address…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Address unresolved")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if pairedMatch != nil {
                    Text("Paired")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(palette.accent.opacity(0.14), in: Capsule())
                } else {
                    Text("Pair")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var statusColor: Color {
        switch manager.connectionStatus {
        case .connected: return palette.accent
        case .connecting, .reconnecting: return palette.warning
        case .unauthorized, .failed: return palette.danger
        case .disconnected: return palette.secondaryText
        }
    }
}
