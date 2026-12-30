import AcidScopeProtocol
import SwiftUI

struct PresetLibraryView: View {
    let manager: RemoteConnectionManager
    let settings: RemoteSettingsStore

    @Environment(\.colorScheme) private var systemColorScheme

    @State private var searchText: String = ""
    @State private var favoritesOnly: Bool = false
    @State private var selectedPlaylistId: String?
    @State private var selectedTag: String?
    @State private var presets: [PresetInfo] = []
    @State private var totalCount: Int = 0
    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var searchDebounceTask: Task<Void, Never>?

    private let pageSize = 100

    private var palette: AcidScopeiOSPalette {
        AcidScopeiOSTheme.palette(
            for: settings.themeMode,
            appearance: settings.appearanceMode,
            system: systemColorScheme
        )
    }

    private var selectedPlaylistName: String? {
        guard let selectedPlaylistId else { return nil }
        return manager.playlists.first { $0.id == selectedPlaylistId }?.name
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let activeName = manager.snapshot?.activePlaylistName {
                    activePlaylistBanner(name: activeName)
                }

                filterBar

                if !manager.tags.isEmpty {
                    tagChipsBar
                }

                Divider()
                    .overlay(palette.bezel.opacity(0.5))

                presetListContent
            }
            .background(palette.windowBackground)
            .navigationTitle("Presets")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Search presets…")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task {
                            await manager.randomPreset(
                                favoritesOnly: favoritesOnly ? true : nil,
                                playlistId: selectedPlaylistId,
                                tag: selectedTag,
                                transition: .soft
                            )
                        }
                    } label: {
                        Image(systemName: "die.face.5")
                    }
                    .disabled(!manager.connectionStatus.isConnected)
                    .accessibilityLabel("Random Preset")
                }
            }
            .task {
                if manager.connectionStatus.isConnected {
                    await reloadPresets()
                }
            }
            .onChange(of: searchText) { _, _ in
                searchDebounceTask?.cancel()
                searchDebounceTask = Task {
                    do {
                        try await Task.sleep(for: .milliseconds(200))
                    } catch {
                        return
                    }
                    await reloadPresets()
                }
            }
            .onChange(of: favoritesOnly) { _, _ in
                Task { await reloadPresets() }
            }
            .onChange(of: selectedPlaylistId) { _, _ in
                Task { await reloadPresets() }
            }
            .onChange(of: selectedTag) { _, _ in
                Task { await reloadPresets() }
            }
            .onChange(of: manager.connectionStatus) { _, status in
                if status.isConnected && presets.isEmpty {
                    Task { await reloadPresets() }
                }
            }
        }
    }

    private func activePlaylistBanner(name: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "music.note.list")
                .foregroundStyle(palette.secondaryAccent)
            Text("Playback Playlist: \(name)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
            Spacer()
            Button("Clear") {
                Task { await manager.setActivePlaylist(id: nil) }
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(palette.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.panelSurface)
    }

    private var filterBar: some View {
        HStack(spacing: 8) {
            Button {
                favoritesOnly.toggle()
            } label: {
                Label("Favorites", systemImage: favoritesOnly ? "star.fill" : "star")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(favoritesOnly ? palette.accent : palette.controlFill, in: Capsule())
                    .foregroundStyle(favoritesOnly ? palette.accentForeground : palette.primaryText)
            }

            Menu {
                Button {
                    selectedPlaylistId = nil
                } label: {
                    if selectedPlaylistId == nil {
                        Label("All Presets", systemImage: "checkmark")
                    } else {
                        Text("All Presets")
                    }
                }

                if !manager.playlists.isEmpty {
                    Divider()
                    ForEach(manager.playlists) { playlist in
                        Button {
                            selectedPlaylistId = playlist.id
                        } label: {
                            if selectedPlaylistId == playlist.id {
                                Label("\(playlist.name) (\(playlist.presetIds.count))", systemImage: "checkmark")
                            } else {
                                Text("\(playlist.name) (\(playlist.presetIds.count))")
                            }
                        }
                    }
                }

                if let selectedPlaylistId {
                    Divider()
                    Button {
                        Task { await manager.setActivePlaylist(id: selectedPlaylistId) }
                    } label: {
                        Label("Use as Active Playback Playlist", systemImage: "play.circle")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "music.note.list")
                    Text(selectedPlaylistName ?? "All Playlists")
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(selectedPlaylistId != nil ? palette.secondaryAccent.opacity(0.22) : palette.controlFill, in: Capsule())
                .foregroundStyle(selectedPlaylistId != nil ? palette.secondaryAccent : palette.primaryText)
            }

            Spacer()

            Text("\(totalCount)")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.secondaryText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var tagChipsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(manager.tags) { tagItem in
                    let isSelected = selectedTag == tagItem.tag
                    Button {
                        selectedTag = isSelected ? nil : tagItem.tag
                    } label: {
                        Text("#\(tagItem.tag) (\(tagItem.count))")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(isSelected ? palette.accent : palette.controlFill, in: Capsule())
                            .foregroundStyle(isSelected ? palette.accentForeground : palette.secondaryText)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private var presetListContent: some View {
        if !manager.connectionStatus.isConnected {
            ContentUnavailableView(
                "Not Connected",
                systemImage: "wifi.slash",
                description: Text("Connect to a paired Mac to browse and launch presets.")
            )
        } else if isLoading && presets.isEmpty {
            VStack {
                Spacer()
                ProgressView("Loading presets…")
                    .tint(palette.accent)
                Spacer()
            }
        } else if presets.isEmpty {
            ContentUnavailableView(
                "No Matching Presets",
                systemImage: "sparkles",
                description: Text("Try clearing your search or filters.")
            )
        } else {
            List {
                ForEach(presets) { preset in
                    presetRow(preset)
                        .listRowBackground(
                            preset.id == manager.snapshot?.currentPreset?.id
                                ? palette.accent.opacity(0.14)
                                : palette.cardSurface
                        )
                        .onAppear {
                            if preset.id == presets.last?.id,
                               presets.count < totalCount,
                               !isLoadingMore {
                                Task { await loadMorePresets() }
                            }
                        }
                }

                if isLoadingMore {
                    HStack {
                        Spacer()
                        ProgressView()
                            .tint(palette.accent)
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .refreshable {
                await manager.refreshAll()
                await reloadPresets()
            }
        }
    }

    private func presetRow(_ preset: PresetInfo) -> some View {
        let isCurrent = preset.id == manager.snapshot?.currentPreset?.id

        return Button {
            guard !preset.isQuarantined else { return }
            Task { await manager.selectPreset(id: preset.id, transition: .soft) }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(preset.title)
                            .font(.subheadline.weight(isCurrent ? .bold : .medium))
                            .foregroundStyle(
                                preset.isQuarantined
                                    ? palette.secondaryText
                                    : (isCurrent ? palette.accent : palette.primaryText)
                            )
                            .lineLimit(1)

                        if preset.isFavorite {
                            Image(systemName: "star.fill")
                                .font(.caption2)
                                .foregroundStyle(palette.warning)
                        }
                    }

                    HStack(spacing: 6) {
                        if let author = preset.author, !author.isEmpty {
                            Text(author)
                                .font(.caption)
                                .foregroundStyle(palette.secondaryText)
                                .lineLimit(1)
                        }

                        if preset.isQuarantined {
                            Text("QUARANTINED")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundStyle(palette.danger)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(palette.danger.opacity(0.15), in: Capsule())
                        }

                        ForEach(preset.tags.prefix(3), id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundStyle(palette.secondaryAccent)
                        }
                    }
                }

                Spacer()

                if isCurrent {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(palette.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(preset.isQuarantined)
        .contextMenu {
            if !preset.isQuarantined {
                Button {
                    Task { await manager.selectPreset(id: preset.id, transition: .soft) }
                } label: {
                    Label("Soft Cut", systemImage: "sparkles")
                }
                Button {
                    Task { await manager.selectPreset(id: preset.id, transition: .hard) }
                } label: {
                    Label("Hard Cut", systemImage: "bolt.fill")
                }
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !preset.isQuarantined {
                Button {
                    Task { await manager.selectPreset(id: preset.id, transition: .hard) }
                } label: {
                    Label("Hard Cut", systemImage: "bolt.fill")
                }
                .tint(palette.warning)
            }
        }
    }

    private func reloadPresets() async {
        guard manager.connectionStatus.isConnected else { return }
        isLoading = true
        defer { isLoading = false }

        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let response = try await manager.listPresets(
                query: trimmedQuery.isEmpty ? nil : trimmedQuery,
                favoritesOnly: favoritesOnly ? true : nil,
                tag: selectedTag,
                playlistId: selectedPlaylistId,
                limit: pageSize,
                offset: 0
            )
            presets = response.items
            totalCount = response.totalCount
        } catch {
            // Errors are surfaced through manager.lastError
        }
    }

    private func loadMorePresets() async {
        guard manager.connectionStatus.isConnected, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        let trimmedQuery = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let response = try await manager.listPresets(
                query: trimmedQuery.isEmpty ? nil : trimmedQuery,
                favoritesOnly: favoritesOnly ? true : nil,
                tag: selectedTag,
                playlistId: selectedPlaylistId,
                limit: pageSize,
                offset: presets.count
            )
            let existingIds = Set(presets.map(\.id))
            presets.append(contentsOf: response.items.filter { !existingIds.contains($0.id) })
            totalCount = response.totalCount
        } catch {
            // Ignore transient load-more failures
        }
    }
}
