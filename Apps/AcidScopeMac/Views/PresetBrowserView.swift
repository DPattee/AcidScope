import AcidScopeControl
import AcidScopePresets
import AcidScopeProtocol
import AppKit
import SwiftUI

enum PresetLibrarySelection: Hashable {
    case allPresets
    case favorites
    case playlist(String)
}

struct PresetBrowserState: Equatable {
    var selection: PresetLibrarySelection = .allPresets
    var searchText: String = ""
    var selectedFolder: String = ""
    var expandedLibraryFolders: Set<String> = []
    var selectedTags: Set<String> = []
}

struct PresetBrowserView: View {
    private struct FilterRequest: Equatable {
        let selection: PresetLibrarySelection
        let query: String
        let folder: String
        let tags: Set<String>
        let libraryRevision: Int
    }

    private enum ActiveSheet: Identifiable {
        case createPlaylist(initialPresetIds: [String])
        case renamePlaylist(PresetPlaylist)
        case addPresetsToPlaylist(String)
        case editTags(String)
        case renameTag(String)
        case manageFolders

        var id: String {
            switch self {
            case .createPlaylist: return "createPlaylist"
            case .renamePlaylist(let p): return "renamePlaylist:\(p.id)"
            case .addPresetsToPlaylist(let id): return "addPresets:\(id)"
            case .editTags(let id): return "editTags:\(id)"
            case .renameTag(let tag): return "renameTag:\(tag)"
            case .manageFolders: return "manageFolders"
            }
        }
    }

    private nonisolated static let sidebarPlaylistsCoordinateSpace = "sidebarPlaylistsStack"

    @Bindable var controller: AcidScopeAppController
    @Binding var state: PresetBrowserState
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var activeSheet: ActiveSheet?
    @State private var displayedPresets: [PresetInfo]
    @State private var displayedPresetsRevision: Int = 0
    @State private var scrollResetToken: Int = 0
    @State private var lastFilterRequest: FilterRequest?
    @State private var sidebarPlaylistFrames: [String: CGRect] = [:]
    private enum SidebarCursor: Equatable {
        case openHand
        case closedHand
    }

    @State private var draggingSidebarPlaylistId: String?
    @State private var hoveredSidebarDragHandleId: String?
    @State private var activeSidebarCursor: SidebarCursor?
    @State private var sidebarDragStartY: CGFloat = 0
    @State private var sidebarDragPointerY: CGFloat = 0
    @State private var sidebarDropIndex: Int?

    init(controller: AcidScopeAppController, state: Binding<PresetBrowserState>) {
        self.controller = controller
        self._state = state
        let initial = state.wrappedValue
        let isUnfiltered = initial.selection == .allPresets
            && initial.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && initial.selectedFolder.isEmpty
            && initial.selectedTags.isEmpty
        if isUnfiltered {
            self._displayedPresets = State(initialValue: controller.presets)
            self._lastFilterRequest = State(
                initialValue: FilterRequest(
                    selection: .allPresets,
                    query: "",
                    folder: "",
                    tags: [],
                    libraryRevision: controller.libraryRevision
                )
            )
        } else {
            self._displayedPresets = State(initialValue: [])
            self._lastFilterRequest = State(initialValue: nil)
        }
    }

    private var clampedSidebarDragOffsetY: CGFloat {
        sidebarDragPointerY - sidebarDragStartY
    }

    private var selectedPlaylist: PresetPlaylist? {
        guard case .playlist(let id) = state.selection else { return nil }
        return controller.playlists.first { $0.id == id }
    }

    private var isFavoritesSelected: Bool {
        if case .favorites = state.selection { return true }
        return false
    }

    private var currentFilterRequest: FilterRequest {
        FilterRequest(
            selection: state.selection,
            query: state.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            folder: state.selectedFolder,
            tags: state.selectedTags,
            libraryRevision: controller.libraryRevision
        )
    }

    private var canReorder: Bool {
        selectedPlaylist != nil
            && state.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && state.selectedFolder.isEmpty
            && state.selectedTags.isEmpty
    }

    var body: some View {
        let resolvedScheme = controller.appearanceMode.resolvedColorScheme(system: systemColorScheme)
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            colorScheme: resolvedScheme
        )
        let tablePalette = PresetTablePalette(
            themeMode: controller.themeMode,
            colorScheme: resolvedScheme,
            palette: palette
        )

        HStack(spacing: 0) {
            librarySidebar(palette: palette)

            Divider()
                .overlay(palette.bezel.opacity(0.6))

            presetListPane(palette: palette, tablePalette: tablePalette)
        }
        .tint(palette.accent)
        .task(id: currentFilterRequest) {
            await refreshDisplayedPresets(for: currentFilterRequest)
        }
        .onAppear {
            if case .playlist(let id) = state.selection,
               !controller.playlists.contains(where: { $0.id == id }) {
                state.selection = .allPresets
            }
            let validTags = Set(controller.availableTags.map(\.tag))
            state.selectedTags = state.selectedTags.intersection(validTags)
            let validFolders = Set(controller.folders)
            if !state.selectedFolder.isEmpty && !validFolders.contains(state.selectedFolder) {
                state.selectedFolder = ""
            }
            state.expandedLibraryFolders = state.expandedLibraryFolders.intersection(validFolders)
            ensureAncestorsExpanded(for: state.selectedFolder)
        }
        .onChange(of: controller.playlists) { _, newPlaylists in
            if case .playlist(let id) = state.selection,
               !newPlaylists.contains(where: { $0.id == id }) {
                state.selection = .allPresets
            }
            if newPlaylists.count <= 1 {
                cancelSidebarDrag()
            }
        }
        .onChange(of: state.selection) { _, _ in
            scrollResetToken &+= 1
        }
        .onDisappear {
            hoveredSidebarDragHandleId = nil
            cancelSidebarDrag()
        }
        .onChange(of: controller.availableTags) { _, newTags in
            let valid = Set(newTags.map(\.tag))
            state.selectedTags = state.selectedTags.intersection(valid)
        }
        .onChange(of: controller.folders) { _, newFolders in
            let valid = Set(newFolders)
            if !state.selectedFolder.isEmpty && !valid.contains(state.selectedFolder) {
                state.selectedFolder = ""
            }
            state.expandedLibraryFolders = state.expandedLibraryFolders.intersection(valid)
        }
        .onChange(of: state.selectedFolder) { _, newFolder in
            scrollResetToken &+= 1
            ensureAncestorsExpanded(for: newFolder)
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .createPlaylist(let presetIds):
                TextPromptSheet(
                    controller: controller,
                    title: "New Playlist",
                    subtitle: presetIds.isEmpty
                        ? "Create a custom ordered playlist."
                        : "Creates a playlist with \(presetIds.count) preset\(presetIds.count == 1 ? "" : "s").",
                    placeholder: "Playlist name",
                    confirmLabel: "Create"
                ) { name in
                    if let created = controller.createPlaylist(name: name, presetIds: presetIds) {
                        state.selection = .playlist(created.id)
                        state.selectedFolder = ""
                    }
                }

            case .renamePlaylist(let playlist):
                TextPromptSheet(
                    controller: controller,
                    title: "Rename Playlist",
                    placeholder: "Playlist name",
                    confirmLabel: "Save",
                    initialValue: playlist.name
                ) { name in
                    controller.renamePlaylist(id: playlist.id, name: name)
                }

            case .addPresetsToPlaylist(let playlistId):
                AddPresetsToPlaylistSheet(controller: controller, playlistId: playlistId)

            case .editTags(let presetId):
                PresetTagEditorSheet(controller: controller, presetId: presetId)

            case .renameTag(let oldTag):
                TextPromptSheet(
                    controller: controller,
                    title: "Rename Tag",
                    placeholder: "New tag name",
                    confirmLabel: "Rename",
                    initialValue: oldTag
                ) { newTag in
                    controller.renameTag(from: oldTag, to: newTag)
                }

            case .manageFolders:
                ManagePresetFoldersSheet(controller: controller)
            }
        }
    }

    // MARK: - Filtering

    private func refreshDisplayedPresets(for request: FilterRequest) async {
        if lastFilterRequest == request {
            return
        }

        if request.selection == .allPresets
            && request.query.isEmpty
            && request.folder.isEmpty
            && request.tags.isEmpty {
            displayedPresets = controller.presets
            displayedPresetsRevision &+= 1
            lastFilterRequest = request
            return
        }

        let shouldDebounce = !request.query.isEmpty && lastFilterRequest.map {
            $0.query != request.query
                && $0.selection == request.selection
                && $0.folder == request.folder
                && $0.tags == request.tags
                && $0.libraryRevision == request.libraryRevision
        } ?? false
        if shouldDebounce {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
        }

        let manager = controller.presetManager
        let query = request.query
        let folder = request.folder.isEmpty ? nil : request.folder
        let favoritesOnly: Bool
        let playlistId: String?
        switch request.selection {
        case .allPresets:
            favoritesOnly = false
            playlistId = nil
        case .favorites:
            favoritesOnly = true
            playlistId = nil
        case .playlist(let id):
            favoritesOnly = false
            playlistId = id
        }
        let tags = request.tags

        let results = await Task.detached(priority: .userInitiated) {
            manager.list(
                query: query,
                folder: folder,
                favoritesOnly: favoritesOnly,
                tags: tags,
                playlistId: playlistId
            )
        }.value

        guard !Task.isCancelled else { return }
        displayedPresets = results
        displayedPresetsRevision &+= 1
        lastFilterRequest = request
    }

    // MARK: - Left Library Sidebar

    private func librarySidebar(palette: AcidScopePalette) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // LIBRARY
                VStack(alignment: .leading, spacing: 3) {
                    Text("LIBRARY")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.horizontal, 8)

                    sidebarRow(
                        title: "All Presets",
                        icon: "sparkles",
                        count: controller.presetCount,
                        isSelected: state.selection == .allPresets && state.selectedFolder.isEmpty,
                        palette: palette
                    ) {
                        state.selection = .allPresets
                        state.selectedFolder = ""
                    }

                    sidebarRow(
                        title: "Favorites",
                        icon: "star.fill",
                        count: controller.favoritesCount,
                        isSelected: state.selection == .favorites,
                        palette: palette
                    ) {
                        state.selection = .favorites
                        state.selectedFolder = ""
                    }

                    let visibleFolders = visibleLibraryFolders(from: controller.folderSummaries)
                    ForEach(visibleFolders, id: \.folder.id) { item in
                        libraryFolderRow(
                            folder: item.folder,
                            hasChildren: item.hasChildren,
                            palette: palette
                        )
                    }
                }

                // PLAYLISTS
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("PLAYLISTS")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(palette.secondaryText)
                        Spacer()
                        Button {
                            activeSheet = .createPlaylist(initialPresetIds: [])
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.accent)
                        }
                        .buttonStyle(.plain)
                        .help("New Playlist")
                    }
                    .padding(.horizontal, 8)

                    if controller.playlists.isEmpty {
                        Text("No playlists yet")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                    } else {
                        let playlists = controller.playlists
                        let canReorderPlaylists = playlists.count > 1
                        let sourcePlaylistIndex = draggingSidebarPlaylistId.flatMap { id in
                            playlists.firstIndex(where: { $0.id == id })
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(playlists.enumerated()), id: \.element.id) { index, playlist in
                                let isActive = controller.activePlaylistId == playlist.id
                                let isSelected = state.selection == .playlist(playlist.id)
                                let isDragging = canReorderPlaylists && draggingSidebarPlaylistId == playlist.id
                                let showDropBefore = canReorderPlaylists && isEffectiveSidebarDropSlot(index, sourceIndex: sourcePlaylistIndex)
                                let showDropAfter = canReorderPlaylists && (index == playlists.count - 1) && isEffectiveSidebarDropSlot(playlists.count, sourceIndex: sourcePlaylistIndex)
                                let count = controller.playlistPlayableCounts[playlist.id] ?? 0

                                playlistSidebarRow(
                                    playlist: playlist,
                                    playlists: playlists,
                                    canReorder: canReorderPlaylists,
                                    isActive: isActive,
                                    isSelected: isSelected,
                                    isDragging: isDragging,
                                    count: count,
                                    palette: palette
                                )
                                .onGeometryChange(
                                    for: CGRect.self,
                                    of: { proxy in
                                        proxy.frame(in: .named(Self.sidebarPlaylistsCoordinateSpace))
                                    },
                                    action: { frame in
                                        if draggingSidebarPlaylistId == nil {
                                            sidebarPlaylistFrames[playlist.id] = frame
                                        }
                                    }
                                )
                                .overlay(alignment: .top) {
                                    if showDropBefore {
                                        dropIndicatorBar(palette: palette)
                                            .offset(y: -3.5)
                                    }
                                }
                                .overlay(alignment: .bottom) {
                                    if showDropAfter {
                                        dropIndicatorBar(palette: palette)
                                            .offset(y: 3.5)
                                    }
                                }
                                .offset(y: isDragging ? clampedSidebarDragOffsetY : 0)
                                .zIndex(isDragging ? 10 : 0)
                                .shadow(color: isDragging ? Color.black.opacity(0.28) : .clear, radius: isDragging ? 6 : 0, y: isDragging ? 3 : 0)
                                .help("\(playlist.name) (\(playlist.slug))")
                                .contextMenu {
                                    if isActive {
                                        Button("Stop") {
                                            controller.activatePlaylist(id: nil, loadIfNeeded: false)
                                        }
                                    } else {
                                        Button("Play") {
                                            controller.activatePlaylist(id: playlist.id)
                                        }
                                    }
                                    Button("Add Presets…") {
                                        activeSheet = .addPresetsToPlaylist(playlist.id)
                                    }
                                    Button("Copy API Name") {
                                        copyToPasteboard(playlist.slug)
                                    }
                                    if canReorderPlaylists {
                                        Divider()
                                        Button("Move Up") {
                                            controller.movePlaylists(fromOffsets: IndexSet(integer: index), toOffset: max(0, index - 1))
                                        }
                                        .disabled(index == 0)
                                        Button("Move Down") {
                                            controller.movePlaylists(fromOffsets: IndexSet(integer: index), toOffset: min(playlists.count, index + 2))
                                        }
                                        .disabled(index >= playlists.count - 1)
                                    }
                                    Divider()
                                    Button("Rename…") {
                                        activeSheet = .renamePlaylist(playlist)
                                    }
                                    Button("Duplicate") {
                                        if let copy = controller.duplicatePlaylist(id: playlist.id) {
                                            state.selection = .playlist(copy.id)
                                            state.selectedFolder = ""
                                        }
                                    }
                                    Divider()
                                    Button("Delete", role: .destructive) {
                                        controller.deletePlaylist(id: playlist.id)
                                    }
                                }
                            }
                        }
                        .coordinateSpace(name: Self.sidebarPlaylistsCoordinateSpace)
                    }
                }

                // TAGS
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("TAGS")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(palette.secondaryText)
                        Spacer()
                        if !state.selectedTags.isEmpty {
                            Button("Clear") {
                                state.selectedTags.removeAll()
                            }
                            .font(.system(size: 9, weight: .semibold))
                            .buttonStyle(.plain)
                            .foregroundStyle(palette.accent)
                        }
                    }
                    .padding(.horizontal, 8)

                    if controller.availableTags.isEmpty {
                        Text("Add tags via row menu or tag icon")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                    } else {
                        ForEach(controller.availableTags) { summary in
                            let isFiltered = state.selectedTags.contains(summary.tag)
                            sidebarRow(
                                title: "#\(summary.tag)",
                                icon: "tag",
                                iconColor: isFiltered ? palette.accent : palette.secondaryText,
                                count: summary.count,
                                isSelected: isFiltered,
                                isMonospaced: true,
                                palette: palette
                            ) {
                                toggleTagFilter(summary.tag)
                            }
                            .contextMenu {
                                Button("Create Playlist from \"#\(summary.tag)\"") {
                                    let ids = controller.presetManager.list(tag: summary.tag).map(\.id)
                                    if let created = controller.createPlaylist(name: "#\(summary.tag)", presetIds: ids) {
                                        state.selection = .playlist(created.id)
                                        state.selectedFolder = ""
                                    }
                                }
                                Divider()
                                Button("Rename Tag…") {
                                    activeSheet = .renameTag(summary.tag)
                                }
                                Button("Delete Tag", role: .destructive) {
                                    state.selectedTags.remove(summary.tag)
                                    controller.deleteTag(summary.tag)
                                }
                            }
                        }
                    }
                }
            }
            .padding(8)
        }
        .frame(width: 184)
        .background(palette.panelSurface.opacity(0.45))
    }

    private func sidebarRow(
        title: String,
        icon: String,
        iconColor: Color? = nil,
        count: Int,
        isSelected: Bool,
        isMonospaced: Bool = false,
        palette: AcidScopePalette,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(iconColor ?? (isSelected ? palette.accent : palette.secondaryText))
                    .frame(width: 14)
                Text(title)
                    .font(isMonospaced ? .system(size: 11, weight: isSelected ? .semibold : .regular, design: .monospaced) : .system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? palette.accent : palette.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(count)")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(isSelected ? palette.accent.opacity(0.16) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func playlistSidebarRow(
        playlist: PresetPlaylist,
        playlists: [PresetPlaylist],
        canReorder: Bool,
        isActive: Bool,
        isSelected: Bool,
        isDragging: Bool,
        count: Int,
        palette: AcidScopePalette
    ) -> some View {
        HStack(spacing: 6) {
            if canReorder {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(palette.secondaryText.opacity(isDragging ? 1.0 : 0.65))
                    .frame(width: 12, height: 18)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if hovering {
                            hoveredSidebarDragHandleId = playlist.id
                        } else if hoveredSidebarDragHandleId == playlist.id {
                            hoveredSidebarDragHandleId = nil
                        }
                        updateSidebarCursor()
                    }
                    .onDisappear {
                        if hoveredSidebarDragHandleId == playlist.id {
                            hoveredSidebarDragHandleId = nil
                            updateSidebarCursor()
                        }
                    }
            }
            Image(systemName: isActive ? "play.fill" : "music.note.list")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isActive ? palette.accent : (isSelected ? palette.accent : palette.secondaryText))
                .frame(width: 14)
            Text(playlist.name)
                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? palette.accent : palette.primaryText)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text("\(count)")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(palette.secondaryText)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isDragging ? palette.accent.opacity(0.22) : (isSelected ? palette.accent.opacity(0.16) : Color.clear))
        )
        .overlay {
            if isDragging {
                RoundedRectangle(cornerRadius: 5)
                    .stroke(palette.accent.opacity(0.8), lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.sidebarPlaylistsCoordinateSpace))
                .onChanged { value in
                    handleSidebarDragChanged(playlist: playlist, value: value, playlists: playlists)
                }
                .onEnded { value in
                    handleSidebarDragEnded(playlist: playlist, value: value, playlists: playlists)
                },
            isEnabled: canReorder
        )
        .onTapGesture {
            guard draggingSidebarPlaylistId == nil else { return }
            state.selection = .playlist(playlist.id)
            state.selectedFolder = ""
        }
    }

    private func libraryFolderRow(
        folder: PresetFolderInfo,
        hasChildren: Bool,
        palette: AcidScopePalette
    ) -> some View {
        let isSelected = state.selection == .allPresets && state.selectedFolder == folder.path
        let isExpanded = state.expandedLibraryFolders.contains(folder.path)
        let leadingIndent = CGFloat(folder.depth) * 12

        return HStack(spacing: 4) {
            if hasChildren {
                Button {
                    if isExpanded {
                        state.expandedLibraryFolders.remove(folder.path)
                    } else {
                        state.expandedLibraryFolders.insert(folder.path)
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(palette.secondaryText)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "Collapse \(folder.displayName)" : "Expand \(folder.displayName)")
            } else {
                Spacer()
                    .frame(width: 12, height: 18)
            }

            Button {
                state.selection = .allPresets
                state.selectedFolder = folder.path
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isSelected ? "folder.fill" : "folder")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isSelected ? palette.accent : palette.secondaryText)
                        .frame(width: 13)
                    Text(folder.displayName)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? palette.accent : palette.primaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("\(folder.presetCount)")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(palette.secondaryText)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 4 + leadingIndent)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isSelected ? palette.accent.opacity(0.16) : Color.clear)
        )
        .help(folder.path)
        .contextMenu {
            if folder.isUserRoot, let url = folder.rootURL {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                Divider()
                Button("Remove Folder", role: .destructive) {
                    controller.removePresetFolder(url)
                }
                Button("Manage Folders…") {
                    activeSheet = .manageFolders
                }
            } else {
                Button("Manage Folders…") {
                    activeSheet = .manageFolders
                }
            }
        }
    }

    private func isEffectiveSidebarDropSlot(_ slot: Int, sourceIndex: Int?) -> Bool {
        guard let drop = sidebarDropIndex, let src = sourceIndex else { return false }
        return drop == slot && drop != src && drop != src + 1
    }

    private func computeSidebarDropIndex(pointerY: CGFloat, playlists: [PresetPlaylist]) -> Int {
        for (index, item) in playlists.enumerated() {
            if let frame = sidebarPlaylistFrames[item.id], pointerY < frame.midY {
                return index
            }
        }
        return playlists.count
    }

    private func handleSidebarDragChanged(
        playlist: PresetPlaylist,
        value: DragGesture.Value,
        playlists: [PresetPlaylist]
    ) {
        if draggingSidebarPlaylistId != playlist.id {
            draggingSidebarPlaylistId = playlist.id
            sidebarDragStartY = value.startLocation.y
            updateSidebarCursor()
        }
        sidebarDragPointerY = value.location.y
        sidebarDropIndex = computeSidebarDropIndex(pointerY: sidebarDragPointerY, playlists: playlists)
    }

    private func handleSidebarDragEnded(
        playlist: PresetPlaylist,
        value: DragGesture.Value,
        playlists: [PresetPlaylist]
    ) {
        let dropIndex = computeSidebarDropIndex(pointerY: value.location.y, playlists: playlists)
        if let sourceIndex = playlists.firstIndex(where: { $0.id == playlist.id }),
           dropIndex != sourceIndex && dropIndex != sourceIndex + 1 {
            controller.movePlaylists(fromOffsets: IndexSet(integer: sourceIndex), toOffset: dropIndex)
        }
        cancelSidebarDrag()
    }

    private func cancelSidebarDrag() {
        draggingSidebarPlaylistId = nil
        sidebarDropIndex = nil
        updateSidebarCursor()
    }

    private func updateSidebarCursor() {
        let desired: SidebarCursor? = draggingSidebarPlaylistId != nil
            ? .closedHand
            : (hoveredSidebarDragHandleId != nil ? .openHand : nil)
        guard desired != activeSidebarCursor else { return }
        if activeSidebarCursor != nil {
            NSCursor.pop()
        }
        if let desired {
            switch desired {
            case .openHand: NSCursor.openHand.push()
            case .closedHand: NSCursor.closedHand.push()
            }
        }
        activeSidebarCursor = desired
    }

    // MARK: - Right Preset Pane

    private func presetListPane(palette: AcidScopePalette, tablePalette: PresetTablePalette) -> some View {
        let reorderable = canReorder
        let browsedPlaylist = selectedPlaylist

        return VStack(spacing: 0) {
            presetToolbar(palette: palette)

            if let playlist = browsedPlaylist {
                playlistHeaderBanner(playlist: playlist, palette: palette)
            } else if let active = controller.activePlaylist {
                activePlaybackBanner(active: active, palette: palette)
            }

            if !state.selectedTags.isEmpty {
                activeTagFilterBar(palette: palette)
            }

            Divider()
                .overlay(palette.bezel.opacity(0.6))

            PresetTableView(
                items: displayedPresets,
                itemsRevision: displayedPresetsRevision,
                currentPresetId: controller.currentPreset?.id,
                selectedTags: state.selectedTags,
                canReorder: reorderable,
                browsedPlaylist: browsedPlaylist,
                playlistsProvider: { controller.playlists },
                palette: tablePalette,
                scrollResetToken: scrollResetToken,
                onActivatePreset: { presetId, transition in
                    loadPresetInCurrentContext(id: presetId, transition: transition)
                },
                onToggleFavorite: { presetId in
                    controller.toggleFavorite(id: presetId)
                },
                onToggleTagFilter: { tag in
                    toggleTagFilter(tag)
                },
                onEditTags: { presetId in
                    activeSheet = .editTags(presetId)
                },
                onRemoveFromPlaylist: { presetId, playlistId in
                    controller.removePresets([presetId], fromPlaylist: playlistId)
                },
                onCopySlug: { slug in
                    copyToPasteboard(slug)
                },
                onTogglePlaylistMembership: { presetId, playlistId, isMember in
                    if isMember {
                        controller.removePresets([presetId], fromPlaylist: playlistId)
                    } else {
                        controller.addPresets([presetId], toPlaylist: playlistId)
                    }
                },
                onCreatePlaylistWithPreset: { presetId in
                    activeSheet = .createPlaylist(initialPresetIds: [presetId])
                },
                onMovePresets: { playlistId, fromOffsets, toOffset in
                    controller.moveVisiblePresets(
                        inPlaylist: playlistId,
                        visiblePresetIds: displayedPresets.map(\.id),
                        fromOffsets: fromOffsets,
                        toOffset: toOffset
                    )
                },
                onClearQuarantine: { presetId in
                    controller.unquarantinePreset(id: presetId)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
                .overlay(palette.bezel.opacity(0.5))

            presetFooterBar(shownCount: displayedPresets.count, canReorder: reorderable, palette: palette)
        }
    }

    private func presetToolbar(palette: AcidScopePalette) -> some View {
        HStack(spacing: 8) {
            TextField("Search presets, authors, or tags...", text: $state.searchText)
                .textFieldStyle(.roundedBorder)

            Menu {
                Toggle(
                    "All Folders",
                    isOn: Binding(
                        get: { state.selectedFolder.isEmpty },
                        set: { _ in state.selectedFolder = "" }
                    )
                )

                if !controller.folderSummaries.isEmpty {
                    Divider()
                    ForEach(controller.folderSummaries) { folder in
                        Toggle(
                            folderMenuTitle(for: folder),
                            isOn: Binding(
                                get: { state.selectedFolder == folder.path },
                                set: { _ in state.selectedFolder = folder.path }
                            )
                        )
                    }
                }

                Divider()
                Button {
                    Task { @MainActor in
                        controller.addPresetFolder()
                    }
                } label: {
                    Label("Add Folder…", systemImage: "folder.badge.plus")
                }

                Button {
                    activeSheet = .manageFolders
                } label: {
                    Label("Manage Folders…", systemImage: "folder.badge.gearshape")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                    Text(state.selectedFolder.isEmpty ? "All Folders" : state.selectedFolder)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 185)
            .help(state.selectedFolder.isEmpty ? "All Folders" : state.selectedFolder)

            Button {
                controller.rescanPresetsAsync()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .controlSize(.small)
            .disabled(controller.isRescanningPresets)
            .help("Rescan Preset Folders")
        }
        .padding(10)
    }

    private func folderMenuTitle(for folder: PresetFolderInfo) -> String {
        guard folder.depth > 0 else { return folder.displayName }
        return String(repeating: "\u{00A0}\u{00A0}\u{00A0}\u{00A0}", count: folder.depth) + folder.displayName
    }

    private func visibleLibraryFolders(from summaries: [PresetFolderInfo]) -> [(folder: PresetFolderInfo, hasChildren: Bool)] {
        let parentPaths = Set(summaries.compactMap(\.parentPath))
        return summaries.compactMap { folder in
            if folder.depth > 0 {
                var ancestor = folder.parentPath
                while let current = ancestor {
                    if !state.expandedLibraryFolders.contains(current) {
                        return nil
                    }
                    ancestor = parentFolderPath(of: current)
                }
            }
            return (folder: folder, hasChildren: parentPaths.contains(folder.path))
        }
    }

    private func ensureAncestorsExpanded(for folderPath: String) {
        guard !folderPath.isEmpty else { return }
        var ancestor = parentFolderPath(of: folderPath)
        while let current = ancestor {
            state.expandedLibraryFolders.insert(current)
            ancestor = parentFolderPath(of: current)
        }
    }

    private func parentFolderPath(of path: String) -> String? {
        guard let slash = path.lastIndex(of: "/") else { return nil }
        return String(path[..<slash])
    }

    private func activePlaybackBanner(active: PresetPlaylist, palette: AcidScopePalette) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "play.circle.fill")
                .foregroundStyle(palette.accent)
                .font(.system(size: 11))
            Text("Playing playlist: \(active.name)")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
            Spacer()
            Button("Show") {
                state.selection = .playlist(active.id)
                state.selectedFolder = ""
            }
            .buttonStyle(.borderless)
            .font(.caption2)
            .foregroundStyle(palette.accent)
            Button("Clear") {
                controller.activatePlaylist(id: nil, loadIfNeeded: false)
            }
            .buttonStyle(.borderless)
            .font(.caption2)
            .foregroundStyle(palette.secondaryText)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(palette.accent.opacity(0.10))
    }

    private func dropIndicatorBar(palette: AcidScopePalette) -> some View {
        HStack(spacing: 0) {
            Circle()
                .fill(palette.accent)
                .frame(width: 7, height: 7)
            Rectangle()
                .fill(palette.accent)
                .frame(height: 2.5)
        }
        .padding(.horizontal, 8)
        .allowsHitTesting(false)
    }

    private func presetFooterBar(shownCount: Int, canReorder: Bool, palette: AcidScopePalette) -> some View {
        HStack(spacing: 8) {
            Text("\(shownCount) presets shown (\(controller.presetCount) total)")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
            if let active = controller.activePlaylist {
                Text("· Active: \(active.name)")
                    .font(.caption2)
                    .foregroundStyle(palette.accent)
                    .lineLimit(1)
            }
            Spacer()
            Text(canReorder
                 ? "Drag to reorder · Double-click: queue · Option+click: play now"
                 : "Double-click: queue · Option+click: play now")
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(palette.panelSurface.opacity(0.5))
    }

    private func playlistHeaderBanner(playlist: PresetPlaylist, palette: AcidScopePalette) -> some View {
        let isActive = controller.activePlaylistId == playlist.id
        let playable = controller.playlistPlayableCounts[playlist.id] ?? 0

        return HStack(spacing: 8) {
            Image(systemName: "music.note.list")
                .foregroundStyle(palette.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(playlist.name)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                Text("\(playable) playable · \(playlist.presetIds.count) total · \(playlist.slug)")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }

            Spacer()

            Button {
                if isActive {
                    controller.activatePlaylist(id: nil, loadIfNeeded: false)
                } else {
                    controller.activatePlaylist(id: playlist.id)
                }
            } label: {
                Label(isActive ? "Active" : "Play", systemImage: isActive ? "checkmark.circle.fill" : "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .tint(isActive ? palette.secondaryAccent : palette.accent)
            .foregroundStyle(palette.accentForeground)
            .controlSize(.small)

            Button {
                activeSheet = .addPresetsToPlaylist(playlist.id)
            } label: {
                Label("Add Presets…", systemImage: "plus")
            }
            .controlSize(.small)

            Button("Rename") {
                activeSheet = .renamePlaylist(playlist)
            }
            .controlSize(.small)

            Button(role: .destructive) {
                controller.deletePlaylist(id: playlist.id)
            } label: {
                Image(systemName: "trash")
            }
            .controlSize(.small)
            .help("Delete Playlist")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(palette.accent.opacity(0.08))
    }

    private func activeTagFilterBar(palette: AcidScopePalette) -> some View {
        let sortedTags = state.selectedTags.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.accent)
                ForEach(sortedTags, id: \.self) { tag in
                    HStack(spacing: 3) {
                        Text("#\(tag)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(palette.accent)
                        Button {
                            state.selectedTags.remove(tag)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(palette.secondaryText)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(palette.accent.opacity(0.14))
                    .clipShape(Capsule())
                }

                Button("Clear Tags") {
                    state.selectedTags.removeAll()
                }
                .buttonStyle(.borderless)
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)

                Button {
                    activeSheet = .createPlaylist(initialPresetIds: displayedPresets.map(\.id))
                } label: {
                    Label("Save as Playlist", systemImage: "text.badge.plus")
                        .font(.caption2)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
        }
        .background(palette.panelSurface.opacity(0.6))
    }

    // MARK: - Helpers

    private func loadPresetInCurrentContext(id: String, transition: TransitionType) {
        let playlistId: String?
        if case .playlist(let plId) = state.selection {
            playlistId = plId
        } else {
            playlistId = nil
        }
        controller.selectPreset(
            id: id,
            playlistId: playlistId,
            updateActivePlaylist: true,
            transition: transition
        )
    }

    private func toggleTagFilter(_ tag: String) {
        if state.selectedTags.contains(tag) {
            state.selectedTags.remove(tag)
        } else {
            state.selectedTags.insert(tag)
        }
    }

    private func copyToPasteboard(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }
}
