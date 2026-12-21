import AcidScopeControl
import AcidScopeProtocol
import AppKit
import SwiftUI

struct PresetBrowserView: View {
    @Bindable var controller: AcidScopeAppController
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
        let accent = AcidScopeTheme.accent(for: controller.themeMode)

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

            Divider()

            List(filteredPresets) { preset in
                let isCurrent = controller.currentPreset?.id == preset.id
                HStack(spacing: 10) {
                    Button {
                        controller.toggleFavorite(id: preset.id)
                    } label: {
                        Image(systemName: preset.isFavorite ? "star.fill" : "star")
                            .foregroundStyle(preset.isFavorite ? AcidScopeTheme.amber : .secondary)
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(preset.title)
                                .font(.system(size: 12, weight: isCurrent ? .bold : .regular, design: .monospaced))
                                .foregroundStyle(isCurrent ? accent : .primary)
                            if preset.isQuarantined {
                                Text("QUARANTINED")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.red.opacity(0.25))
                                    .foregroundStyle(.red)
                                    .clipShape(RoundedRectangle(cornerRadius: 3))
                            }
                        }
                        Text("\(preset.author ?? "Unknown") · \(preset.folder)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if preset.playCount > 0 {
                        Text("\(preset.playCount)×")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    let hard = NSEvent.modifierFlags.contains(.option)
                    controller.selectPreset(id: preset.id, transition: hard ? .hard : .soft)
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

            HStack {
                Text("\(filteredPresets.count) presets shown (\(controller.presets.count) total)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Double-click: soft cut · Option+double-click: hard cut")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
    }
}
