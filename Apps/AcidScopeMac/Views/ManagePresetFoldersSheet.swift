import AcidScopeControl
import AcidScopePresets
import AppKit
import SwiftUI

struct ManagePresetFoldersSheet: View {
    @Bindable var controller: AcidScopeAppController

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemColorScheme

    private var userFolders: [PresetUserFolderInfo] {
        let _ = controller.libraryRevision
        return controller.userPresetFolderInfos
    }

    var body: some View {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Manage Preset Folders")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    Text("Add or remove folders scanned for .milk presets. Bundled Starter presets are always included.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(palette.secondaryText)
                }
                .buttonStyle(.plain)
                .help("Close")
            }

            Divider()
                .overlay(palette.bezel.opacity(0.6))

            Group {
                if userFolders.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 26))
                            .foregroundStyle(palette.secondaryText.opacity(0.75))
                        Text("No custom preset folders added.")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.primaryText)
                        Text("Click \"Add Folder…\" below to include your own .milk preset collections.")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(20)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(userFolders.enumerated()), id: \.element.id) { index, folder in
                                folderRow(folder: folder, palette: palette)
                                if index < userFolders.count - 1 {
                                    Divider()
                                        .overlay(palette.bezel.opacity(0.45))
                                        .padding(.leading, 38)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.listBackground)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(palette.bezel.opacity(0.7), lineWidth: 1)
            )

            HStack {
                Button {
                    controller.addPresetFolder()
                } label: {
                    Label("Add Folder…", systemImage: "folder.badge.plus")
                }

                Spacer()

                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
                .foregroundStyle(palette.accentForeground)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 500, height: 360)
        .background(palette.windowBackground)
        .foregroundStyle(palette.primaryText)
        .tint(palette.accent)
        .preferredColorScheme(controller.appearanceMode.preferredColorScheme)
    }

    private func folderRow(folder: PresetUserFolderInfo, palette: AcidScopePalette) -> some View {
        let abbreviatedPath = (folder.url.path as NSString).abbreviatingWithTildeInPath
        let countText = "\(folder.presetCount) preset\(folder.presetCount == 1 ? "" : "s")"

        return HStack(spacing: 10) {
            Image(systemName: folder.exists ? "folder.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 14))
                .foregroundStyle(folder.exists ? palette.accent : palette.warning)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(folder.label)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                    Text(countText)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                    if !folder.exists {
                        Text("MISSING")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(palette.warning.opacity(0.22))
                            .foregroundStyle(palette.warning)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                }
                Text(abbreviatedPath)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder.url.path)
            }

            Spacer(minLength: 8)

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([folder.url])
            } label: {
                Image(systemName: "arrow.up.forward.square")
                    .font(.system(size: 12))
                    .foregroundStyle(folder.exists ? palette.secondaryText : palette.secondaryText.opacity(0.35))
            }
            .buttonStyle(.plain)
            .disabled(!folder.exists)
            .help("Reveal in Finder")

            Button(role: .destructive) {
                controller.removePresetFolder(folder.url)
            } label: {
                Label("Remove", systemImage: "trash")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Remove \(folder.label)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
