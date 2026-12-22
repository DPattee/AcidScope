import AcidScopeControl
import AcidScopeProtocol
import AppKit
import SwiftUI

struct PresetBrowserView: View {
    @Bindable var controller: AcidScopeAppController
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var searchText = ""
    @State private var selectedFolder = ""
    @State private var favoritesOnly = false

    private var filteredPresets: [PresetInfo] {
        controller.presetManager.list(
            query: searchText,
            folder: selectedFolder.isEmpty ? nil : selectedFolder,
            favoritesOnly: favoritesOnly
        )
    }

    var body: some View {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("Search presets...", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                Picker("Folder", selection: $selectedFolder) {
                    Text("All Folders").tag("")
                    ForEach(controller.folders, id: \.self) { folder in
                        Text(folder).tag(folder)
                    }
                }
                .frame(width: 150)

                Toggle("Favorites", isOn: $favoritesOnly)
                    .toggleStyle(.button)
                    .controlSize(.small)

                Button {
                    controller.addPresetFolder()
                } label: {
                    Label("Add Folder", systemImage: "folder.badge.plus")
                }
                .controlSize(.small)

                Button {
                    controller.rescanPresets()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .controlSize(.small)
                .help("Rescan Preset Folders")
            }
            .padding(10)

            if !controller.userPresetFolders.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(controller.userPresetFolders, id: \.path) { url in
                            HStack(spacing: 4) {
                                Image(systemName: "folder.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(palette.accent)
                                Text(url.lastPathComponent)
                                    .font(.caption2)
                                    .foregroundStyle(palette.primaryText)
                                    .lineLimit(1)
                                Button {
                                    controller.removePresetFolder(url)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(palette.secondaryText)
                                }
                                .buttonStyle(.plain)
                                .help("Remove \(url.path)")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(palette.controlFill)
                            .clipShape(Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(palette.bezel.opacity(0.8), lineWidth: 0.75)
                            )
                            .help(url.path)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }
            }

            Divider()
                .overlay(palette.bezel.opacity(0.6))

            List(filteredPresets) { preset in
                let isCurrent = controller.currentPreset?.id == preset.id
                HStack(spacing: 10) {
                    Button {
                        controller.toggleFavorite(id: preset.id)
                    } label: {
                        Image(systemName: preset.isFavorite ? "star.fill" : "star")
                            .foregroundStyle(preset.isFavorite ? palette.secondaryAccent : palette.secondaryText)
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(preset.title)
                                .font(.system(size: 12, weight: isCurrent ? .bold : .regular, design: .monospaced))
                                .foregroundStyle(isCurrent ? palette.accent : palette.primaryText)
                            if preset.isQuarantined {
                                Text("QUARANTINED")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(palette.danger.opacity(0.22))
                                    .foregroundStyle(palette.danger)
                                    .clipShape(RoundedRectangle(cornerRadius: 3))
                                    .help(preset.quarantineReason ?? "Preset failed to load or compile")
                            }
                        }
                        Text("\(preset.author ?? "Unknown") · \(preset.folder)")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                        if preset.isQuarantined, let reason = preset.quarantineReason, !reason.isEmpty {
                            Text(reason)
                                .font(.caption2)
                                .foregroundStyle(palette.danger)
                                .lineLimit(1)
                                .help(reason)
                        }
                    }

                    Spacer()

                    if preset.playCount > 0 {
                        Text("\(preset.playCount)×")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(palette.secondaryText)
                    }
                }
                .padding(.vertical, 2)
                .listRowBackground(isCurrent ? palette.accent.opacity(0.14) : Color.clear)
                .listRowSeparatorTint(palette.bezel.opacity(0.5))
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    let hard = NSEvent.modifierFlags.contains(.option)
                    controller.selectPreset(id: preset.id, transition: hard ? .hard : .soft)
                }
                .onTapGesture(count: 1) {
                    if NSEvent.modifierFlags.contains(.option) {
                        controller.selectPreset(id: preset.id, transition: .hard)
                    }
                }
                .contextMenu {
                    Button("Load (Soft Cut)") {
                        controller.selectPreset(id: preset.id, transition: .soft)
                    }
                    Button("Load (Hard Cut)") {
                        controller.selectPreset(id: preset.id, transition: .hard)
                    }
                    Button(preset.isFavorite ? "Remove Favorite" : "Add Favorite") {
                        controller.toggleFavorite(id: preset.id)
                    }
                    if preset.isQuarantined {
                        Divider()
                        Button("Clear Quarantine") {
                            controller.unquarantinePreset(id: preset.id)
                        }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(palette.usesNativeChrome ? .automatic : .hidden)
            .background(palette.listBackground)

            Divider()
                .overlay(palette.bezel.opacity(0.5))

            HStack {
                Text("\(filteredPresets.count) presets shown (\(controller.presets.count) total)")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                Spacer()
                Text("Double-click: soft cut · Option+click: hard cut")
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(palette.panelSurface.opacity(0.5))
        }
        .tint(palette.accent)
    }
}
