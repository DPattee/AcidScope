import AcidScopeControl
import AcidScopeProtocol
import SwiftUI

struct TextPromptSheet: View {
    let controller: AcidScopeAppController
    let title: String
    let subtitle: String?
    let placeholder: String
    let confirmLabel: String
    let initialValue: String
    let onConfirm: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var value: String

    init(
        controller: AcidScopeAppController,
        title: String,
        subtitle: String? = nil,
        placeholder: String,
        confirmLabel: String,
        initialValue: String = "",
        onConfirm: @escaping (String) -> Void
    ) {
        self.controller = controller
        self.title = title
        self.subtitle = subtitle
        self.placeholder = placeholder
        self.confirmLabel = confirmLabel
        self.initialValue = initialValue
        self.onConfirm = onConfirm
        self._value = State(initialValue: initialValue)
    }

    private var trimmedValue: String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )

        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(palette.secondaryText)
                }
            }

            TextField(placeholder, text: $value)
                .textFieldStyle(.roundedBorder)
                .onSubmit(submit)

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(confirmLabel) {
                    submit()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
                .foregroundStyle(palette.accentForeground)
                .disabled(trimmedValue.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 380)
        .background(palette.windowBackground)
        .foregroundStyle(palette.primaryText)
        .tint(palette.accent)
        .preferredColorScheme(controller.appearanceMode.preferredColorScheme)
    }

    private func submit() {
        guard !trimmedValue.isEmpty else { return }
        onConfirm(trimmedValue)
        dismiss()
    }
}

struct AddPresetsToPlaylistSheet: View {
    private struct SheetFilterRequest: Equatable {
        let query: String
        let tag: String
        let libraryRevision: Int
    }

    @Bindable var controller: AcidScopeAppController
    let playlistId: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var searchText = ""
    @State private var selectedTag = ""
    @State private var displayedLibrary: [PresetInfo]
    @State private var lastFilterRequest: SheetFilterRequest?
    @State private var orderedExistingIds: [String] = []
    @State private var checkedIds: Set<String> = []
    @State private var didInitialize = false

    init(controller: AcidScopeAppController, playlistId: String) {
        self.controller = controller
        self.playlistId = playlistId
        self._displayedLibrary = State(initialValue: controller.presets)
        self._lastFilterRequest = State(initialValue: SheetFilterRequest(query: "", tag: "", libraryRevision: controller.libraryRevision))
    }

    private var currentFilterRequest: SheetFilterRequest {
        SheetFilterRequest(
            query: searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            tag: selectedTag,
            libraryRevision: controller.libraryRevision
        )
    }

    private var playlist: PresetPlaylist? {
        let _ = controller.libraryRevision
        return controller.playlists.first { $0.id == playlistId }
    }

    var body: some View {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )

        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Manage Presets")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.primaryText)
                    if let playlist {
                        Text(playlist.name)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.accent)
                    }
                }
                Spacer()
                Text("\(checkedIds.count) selected")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
            }

            HStack(spacing: 8) {
                TextField("Search presets or tags...", text: $searchText)
                    .textFieldStyle(.roundedBorder)

                Picker("Tag", selection: $selectedTag) {
                    Text("All Tags").tag("")
                    ForEach(controller.availableTags) { summary in
                        Text("#\(summary.tag) (\(summary.count))").tag(summary.tag)
                    }
                }
                .frame(width: 150)
            }

            Divider()
                .overlay(palette.bezel.opacity(0.6))

            List(displayedLibrary) { preset in
                let isSelected = checkedIds.contains(preset.id)
                Button {
                    if isSelected {
                        checkedIds.remove(preset.id)
                    } else {
                        checkedIds.insert(preset.id)
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? palette.accent : palette.secondaryText)
                            .font(.system(size: 14))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.title)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .regular, design: .monospaced))
                                .foregroundStyle(palette.primaryText)
                                .lineLimit(1)
                            HStack(spacing: 6) {
                                Text("\(preset.author ?? "Unknown") · \(preset.folder)")
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryText)
                                    .lineLimit(1)
                                ForEach(preset.tags.prefix(3), id: \.self) { tag in
                                    Text("#\(tag)")
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(palette.accent)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(palette.accent.opacity(0.12))
                                        .clipShape(Capsule())
                                }
                            }
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(isSelected ? palette.accent.opacity(0.08) : Color.clear)
                .listRowSeparatorTint(palette.bezel.opacity(0.4))
            }
            .listStyle(.inset)
            .scrollContentBackground(palette.usesNativeChrome ? .automatic : .hidden)
            .background(palette.listBackground)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(palette.bezel.opacity(0.7), lineWidth: 1)
            )

            HStack {
                Button("Select Shown") {
                    for preset in displayedLibrary {
                        checkedIds.insert(preset.id)
                    }
                }
                .controlSize(.small)

                Button("Clear Shown") {
                    for preset in displayedLibrary {
                        checkedIds.remove(preset.id)
                    }
                }
                .controlSize(.small)

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save") {
                    let kept = orderedExistingIds.filter { checkedIds.contains($0) }
                    let keptSet = Set(kept)
                    let newlyAdded = controller.presets.compactMap { preset in
                        (checkedIds.contains(preset.id) && !keptSet.contains(preset.id)) ? preset.id : nil
                    }
                    controller.setPlaylistPresets(playlistId: playlistId, presetIds: kept + newlyAdded)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(palette.accent)
                .foregroundStyle(palette.accentForeground)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 520, height: 460)
        .background(palette.windowBackground)
        .foregroundStyle(palette.primaryText)
        .tint(palette.accent)
        .preferredColorScheme(controller.appearanceMode.preferredColorScheme)
        .onAppear {
            guard !didInitialize else { return }
            didInitialize = true
            let existing = controller.playlists.first { $0.id == playlistId }?.presetIds ?? []
            orderedExistingIds = existing
            checkedIds = Set(existing)
        }
        .task(id: currentFilterRequest) {
            let request = currentFilterRequest
            if lastFilterRequest == request {
                return
            }

            if request.query.isEmpty && request.tag.isEmpty {
                displayedLibrary = controller.presets
                lastFilterRequest = request
                return
            }

            let shouldDebounce = !request.query.isEmpty && lastFilterRequest.map {
                $0.query != request.query
                    && $0.tag == request.tag
                    && $0.libraryRevision == request.libraryRevision
            } ?? false
            if shouldDebounce {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
            }

            let manager = controller.presetManager
            let query = request.query
            let tag = request.tag.isEmpty ? nil : request.tag
            let results = await Task.detached(priority: .userInitiated) {
                manager.list(query: query, tag: tag)
            }.value
            guard !Task.isCancelled else { return }
            displayedLibrary = results
            lastFilterRequest = request
        }
    }
}
