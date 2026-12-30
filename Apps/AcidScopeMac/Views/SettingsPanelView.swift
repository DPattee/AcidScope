import AcidScopeControl
import AcidScopePresets
import SwiftUI

struct SettingsPanelView: View {
    @Bindable var controller: AcidScopeAppController
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var isManageFoldersPresented = false

    var body: some View {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            ForEach(UIThemeMode.allCases) { mode in
                                themeCard(for: mode, activePalette: palette)
                            }
                        }

                        Divider()
                            .overlay(palette.bezel.opacity(0.6))

                        HStack(spacing: 12) {
                            Text("Appearance")
                                .font(.caption)
                                .foregroundStyle(palette.primaryText)

                            Spacer()

                            Picker("Appearance", selection: $controller.appearanceMode) {
                                ForEach(UIAppearanceMode.allCases) { mode in
                                    Label(mode.label, systemImage: appearanceIcon(for: mode))
                                        .tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(maxWidth: 260)
                            .controlSize(.small)
                        }
                    }
                    .padding(6)
                } label: {
                    Label("Color Scheme", systemImage: "paintpalette")
                }

                GroupBox {
                    let _ = controller.libraryRevision
                    let folders = controller.userPresetFolderInfos
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Custom Preset Folders")
                                .font(.caption)
                                .foregroundStyle(palette.primaryText)
                            Text(
                                folders.isEmpty
                                    ? "Using bundled Starter presets only."
                                    : "\(folders.count) custom folder\(folders.count == 1 ? "" : "s") configured"
                            )
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                        }

                        Spacer()

                        Button {
                            isManageFoldersPresented = true
                        } label: {
                            Label("Manage Folders…", systemImage: "folder.badge.gearshape")
                        }
                        .controlSize(.small)
                    }
                    .padding(6)
                } label: {
                    Label("Preset Folders", systemImage: "folder")
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Launch at Login")
                                    .font(.caption)
                                    .foregroundStyle(palette.primaryText)
                                Text(controller.launchAtLoginStatus.statusSummary)
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryText)
                            }

                            Spacer()

                            Toggle(
                                "Launch at Login",
                                isOn: Binding(
                                    get: { controller.isLaunchAtLoginEnabled },
                                    set: { controller.setLaunchAtLoginEnabled($0) }
                                )
                            )
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .disabled(controller.launchAtLoginStatus == .notFound)
                        }

                        if controller.launchAtLoginStatus == .requiresApproval {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(palette.warning)
                                Text("Approve AcidScope in Login Items to finish enabling Launch at Login.")
                                    .font(.caption2)
                                    .foregroundStyle(palette.primaryText)
                                Spacer()
                                Button("Open Login Items…") {
                                    controller.openLoginItemsSettings()
                                }
                                .controlSize(.small)
                            }
                        }

                        if let error = controller.launchAtLoginError {
                            HStack(spacing: 8) {
                                Text(error)
                                    .font(.caption2)
                                    .foregroundStyle(palette.danger)
                                Spacer()
                                Button("Open Login Items…") {
                                    controller.openLoginItemsSettings()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(6)
                } label: {
                    Label("Startup", systemImage: "power")
                }

                if controller.isSoftwareUpdaterAvailable {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Automatically check for updates")
                                        .font(.caption)
                                        .foregroundStyle(palette.primaryText)
                                    Text("Periodically check for new AcidScope releases in the background.")
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryText)
                                }

                                Spacer()

                                Toggle(
                                    "Automatically check for updates",
                                    isOn: Binding(
                                        get: { controller.automaticallyChecksForUpdates },
                                        set: { controller.setAutomaticallyChecksForUpdates($0) }
                                    )
                                )
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .disabled(!controller.softwareUpdaterState.isConfigured)
                            }

                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Automatically download updates")
                                        .font(.caption)
                                        .foregroundStyle(palette.primaryText)
                                    Text("Download verified updates silently so they are ready to install.")
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryText)
                                }

                                Spacer()

                                Toggle(
                                    "Automatically download updates",
                                    isOn: Binding(
                                        get: { controller.automaticallyDownloadsUpdates },
                                        set: { controller.setAutomaticallyDownloadsUpdates($0) }
                                    )
                                )
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .disabled(!controller.softwareUpdaterState.isConfigured || !controller.automaticallyChecksForUpdates)
                            }

                            Divider()
                                .overlay(palette.bezel.opacity(0.6))

                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(currentVersionSummary)
                                        .font(.caption)
                                        .foregroundStyle(palette.primaryText)
                                    if let lastCheckDate = controller.lastUpdateCheckDate {
                                        TimelineView(.periodic(from: .now, by: 30)) { context in
                                            Text(lastCheckedSummary(for: lastCheckDate, relativeTo: context.date))
                                                .font(.caption2)
                                                .foregroundStyle(palette.secondaryText)
                                        }
                                    } else {
                                        Text("Last checked: Never")
                                            .font(.caption2)
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                }

                                Spacer()

                                Button("Check for Updates…") {
                                    controller.checkForUpdates()
                                }
                                .controlSize(.small)
                                .disabled(!controller.canCheckForUpdates)
                            }

                            if let error = controller.softwareUpdaterError {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(palette.warning)
                                    Text(error)
                                        .font(.caption2)
                                        .foregroundStyle(palette.danger)
                                    Spacer()
                                }
                            }
                        }
                        .padding(6)
                    } label: {
                        Label("Software Updates", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            }
            .padding(14)
        }
        .groupBoxStyle(AcidScopeGroupBoxStyle(palette: palette))
        .tint(palette.accent)
        .onAppear {
            controller.refreshLaunchAtLoginStatus()
        }
        .sheet(isPresented: $isManageFoldersPresented) {
            ManagePresetFoldersSheet(controller: controller)
        }
    }

    private func themeCard(for mode: UIThemeMode, activePalette: AcidScopePalette) -> some View {
        let isSelected = controller.themeMode == mode
        let previewPalette = AcidScopeTheme.palette(
            for: mode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )

        return Button {
            controller.themeMode = mode
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mode.label)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(activePalette.primaryText)
                            .lineLimit(1)
                        Text(mode.eraSubtitle)
                            .font(.caption2)
                            .foregroundStyle(activePalette.secondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(activePalette.accent)
                            .accessibilityLabel("Selected")
                    }
                }

                HStack(spacing: 5) {
                    ForEach(Array(previewPalette.swatchColors.enumerated()), id: \.offset) { _, color in
                        Circle()
                            .fill(color)
                            .frame(width: 12, height: 12)
                            .overlay(
                                Circle()
                                    .stroke(activePalette.primaryText.opacity(0.22), lineWidth: 0.5)
                            )
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? activePalette.accent.opacity(0.14) : activePalette.controlFill.opacity(0.5))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(isSelected ? activePalette.accent : activePalette.bezel, lineWidth: isSelected ? 1.5 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var currentVersionSummary: String {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let buildVersion = info?["CFBundleVersion"] as? String ?? "0"
        return "Version \(shortVersion) (\(buildVersion))"
    }

    private static let lastCheckedFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .named
        return formatter
    }()

    private func lastCheckedSummary(for date: Date, relativeTo now: Date) -> String {
        let elapsed = now.timeIntervalSince(date)
        if elapsed < 60 && elapsed >= -5 {
            return "Last checked: Just now"
        }
        return "Last checked: \(Self.lastCheckedFormatter.localizedString(for: date, relativeTo: now))"
    }

    private func appearanceIcon(for mode: UIAppearanceMode) -> String {
        switch mode {
        case .dark: return "moon.fill"
        case .light: return "sun.max.fill"
        case .system: return "circle.lefthalf.filled"
        }
    }
}
