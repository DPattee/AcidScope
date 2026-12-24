import AcidScopeControl
import AcidScopePresets
import AcidScopeProtocol
import AppKit
import SwiftUI

struct PresetBrowserView: View {
    private enum LibrarySelection: Hashable {
        case allPresets
        case favorites
        case playlist(String)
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

    private nonisolated static let playlistCoordinateSpace = "presetPlaylistStack"
    private nonisolated static let sidebarPlaylistsCoordinateSpace = "sidebarPlaylistsStack"

    @Bindable var controller: AcidScopeAppController
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var selection: LibrarySelection = .allPresets
    @State private var searchText = ""
    @State private var selectedFolder = ""
    @State private var expandedLibraryFolders: Set<String> = []
    @State private var selectedTags: Set<String> = []
    @State private var activeSheet: ActiveSheet?
    @State private var hoveredPresetId: String?
    @State private var rowFrames: [String: CGRect] = [:]
    @State private var draggingPresetId: String?
    @State private var dragStartYInStack: CGFloat = 0
    @State private var dragPointerYInStack: CGFloat = 0
    @State private var dragLastPointerYInViewport: CGFloat = 0
    @State private var dragDropIndex: Int?
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var scrollContentOffsetY: CGFloat = 0
    @State private var scrollViewportHeight: CGFloat = 0
    @State private var scrollContentHeight: CGFloat = 0
    @State private var autoScrollTask: Task<Void, Never>?
    @State private var latestReorderItems: [PresetInfo] = []
    @State private var sidebarPlaylistFrames: [String: CGRect] = [:]
    @State private var draggingSidebarPlaylistId: String?
    @State private var sidebarDragStartY: CGFloat = 0
    @State private var sidebarDragPointerY: CGFloat = 0
    @State private var sidebarDropIndex: Int?

    private var clampedDragOffsetY: CGFloat {
        let raw = dragPointerYInStack - dragStartYInStack
        guard scrollContentHeight > 0 else { return raw }
        return min(max(raw, -dragStartYInStack), max(0, scrollContentHeight - dragStartYInStack))
    }

    private var clampedSidebarDragOffsetY: CGFloat {
        sidebarDragPointerY - sidebarDragStartY
    }

    private var selectedPlaylist: PresetPlaylist? {
        guard case .playlist(let id) = selection else { return nil }
        return controller.playlists.first { $0.id == id }
    }

    private var isFavoritesSelected: Bool {
        if case .favorites = selection { return true }
        return false
    }

    private var filteredPresets: [PresetInfo] {
        let _ = controller.libraryRevision
        let playlistId: String?
        if case .playlist(let id) = selection {
            playlistId = id
        } else {
            playlistId = nil
        }
        return controller.presetManager.list(
            query: searchText,
            folder: selectedFolder.isEmpty ? nil : selectedFolder,
            favoritesOnly: isFavoritesSelected,
            tags: selectedTags,
            playlistId: playlistId
        )
    }

    private var canReorder: Bool {
        selectedPlaylist != nil
            && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && selectedFolder.isEmpty
            && selectedTags.isEmpty
    }

    private var favoritesCount: Int {
        let _ = controller.libraryRevision
        return controller.presets.filter(\.isFavorite).count
    }

    var body: some View {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )

        HStack(spacing: 0) {
            librarySidebar(palette: palette)

            Divider()
                .overlay(palette.bezel.opacity(0.6))

            presetListPane(palette: palette)
        }
        .tint(palette.accent)
        .onChange(of: controller.playlists) { _, newPlaylists in
            if case .playlist(let id) = selection,
               !newPlaylists.contains(where: { $0.id == id }) {
                selection = .allPresets
            }
            if newPlaylists.count <= 1 {
                cancelSidebarDrag()
            }
        }
        .onDisappear {
            cancelSidebarDrag()
        }
        .onChange(of: controller.availableTags) { _, newTags in
            let valid = Set(newTags.map(\.tag))
            selectedTags = selectedTags.intersection(valid)
        }
        .onChange(of: controller.folders) { _, newFolders in
            let valid = Set(newFolders)
            if !selectedFolder.isEmpty && !valid.contains(selectedFolder) {
                selectedFolder = ""
            }
            expandedLibraryFolders = expandedLibraryFolders.intersection(valid)
        }
        .onChange(of: selectedFolder) { _, newFolder in
            guard !newFolder.isEmpty else { return }
            var ancestor = parentFolderPath(of: newFolder)
            while let current = ancestor {
                expandedLibraryFolders.insert(current)
                ancestor = parentFolderPath(of: current)
            }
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
                        selection = .playlist(created.id)
                        selectedFolder = ""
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
                        count: controller.presets.count,
                        isSelected: selection == .allPresets && selectedFolder.isEmpty,
                        palette: palette
                    ) {
                        selection = .allPresets
                        selectedFolder = ""
                    }

                    sidebarRow(
                        title: "Favorites",
                        icon: "star.fill",
                        count: favoritesCount,
                        isSelected: selection == .favorites,
                        palette: palette
                    ) {
                        selection = .favorites
                        selectedFolder = ""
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
                                let isSelected = selection == .playlist(playlist.id)
                                let isDragging = canReorderPlaylists && draggingSidebarPlaylistId == playlist.id
                                let showDropBefore = canReorderPlaylists && isEffectiveSidebarDropSlot(index, sourceIndex: sourcePlaylistIndex)
                                let showDropAfter = canReorderPlaylists && (index == playlists.count - 1) && isEffectiveSidebarDropSlot(playlists.count, sourceIndex: sourcePlaylistIndex)
                                let count = playableCount(for: playlist)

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
                                            selection = .playlist(copy.id)
                                            selectedFolder = ""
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
                        if !selectedTags.isEmpty {
                            Button("Clear") {
                                selectedTags.removeAll()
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
                            let isFiltered = selectedTags.contains(summary.tag)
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
                                        selection = .playlist(created.id)
                                        selectedFolder = ""
                                    }
                                }
                                Divider()
                                Button("Rename Tag…") {
                                    activeSheet = .renameTag(summary.tag)
                                }
                                Button("Delete Tag", role: .destructive) {
                                    selectedTags.remove(summary.tag)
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
                        guard draggingSidebarPlaylistId == nil else { return }
                        if hovering {
                            NSCursor.openHand.set()
                        } else {
                            NSCursor.arrow.set()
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
            selection = .playlist(playlist.id)
            selectedFolder = ""
        }
    }

    private func libraryFolderRow(
        folder: PresetFolderInfo,
        hasChildren: Bool,
        palette: AcidScopePalette
    ) -> some View {
        let isSelected = selection == .allPresets && selectedFolder == folder.path
        let isExpanded = expandedLibraryFolders.contains(folder.path)
        let leadingIndent = CGFloat(folder.depth) * 12

        return HStack(spacing: 4) {
            if hasChildren {
                Button {
                    if isExpanded {
                        expandedLibraryFolders.remove(folder.path)
                    } else {
                        expandedLibraryFolders.insert(folder.path)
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
                selection = .allPresets
                selectedFolder = folder.path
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
            NSCursor.closedHand.set()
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
        NSCursor.arrow.set()
    }

    // MARK: - Right Preset Pane

    private func presetListPane(palette: AcidScopePalette) -> some View {
        let items = filteredPresets
        let reorderable = canReorder

        return VStack(spacing: 0) {
            presetToolbar(palette: palette)

            if let playlist = selectedPlaylist {
                playlistHeaderBanner(playlist: playlist, palette: palette)
            } else if let active = controller.activePlaylist {
                activePlaybackBanner(active: active, palette: palette)
            }

            if !selectedTags.isEmpty {
                activeTagFilterBar(palette: palette)
            }

            Divider()
                .overlay(palette.bezel.opacity(0.6))

            presetListSection(items: items, canReorder: reorderable, palette: palette)

            Divider()
                .overlay(palette.bezel.opacity(0.5))

            presetFooterBar(shownCount: items.count, canReorder: reorderable, palette: palette)
        }
    }

    private func presetToolbar(palette: AcidScopePalette) -> some View {
        HStack(spacing: 8) {
            TextField("Search presets, authors, or tags...", text: $searchText)
                .textFieldStyle(.roundedBorder)

            Menu {
                Toggle(
                    "All Folders",
                    isOn: Binding(
                        get: { selectedFolder.isEmpty },
                        set: { _ in selectedFolder = "" }
                    )
                )

                if !controller.folderSummaries.isEmpty {
                    Divider()
                    ForEach(controller.folderSummaries) { folder in
                        Toggle(
                            folderMenuTitle(for: folder),
                            isOn: Binding(
                                get: { selectedFolder == folder.path },
                                set: { _ in selectedFolder = folder.path }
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
                    Text(selectedFolder.isEmpty ? "All Folders" : selectedFolder)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 185)
            .help(selectedFolder.isEmpty ? "All Folders" : selectedFolder)

            Button {
                controller.rescanPresets()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .controlSize(.small)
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
                    if !expandedLibraryFolders.contains(current) {
                        return nil
                    }
                    ancestor = parentFolderPath(of: current)
                }
            }
            return (folder: folder, hasChildren: parentPaths.contains(folder.path))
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
                selection = .playlist(active.id)
                selectedFolder = ""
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

    private func presetListSection(items: [PresetInfo], canReorder: Bool, palette: AcidScopePalette) -> some View {
        let sourceIndex = draggingPresetId.flatMap { id in items.firstIndex(where: { $0.id == id }) }

        return ScrollView(.vertical) {
            Group {
                if canReorder {
                    VStack(spacing: 0) {
                        presetRowsStack(items: items, canReorder: true, sourceIndex: sourceIndex, palette: palette)
                    }
                } else {
                    LazyVStack(spacing: 0) {
                        presetRowsStack(items: items, canReorder: false, sourceIndex: nil, palette: palette)
                    }
                }
            }
            .coordinateSpace(name: Self.playlistCoordinateSpace)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollPosition($scrollPosition)
        .onScrollGeometryChange(
            for: ScrollMetrics.self,
            of: { geometry in
                ScrollMetrics(
                    offsetY: geometry.contentOffset.y,
                    viewportHeight: geometry.containerSize.height,
                    contentHeight: geometry.contentSize.height
                )
            },
            action: { _, metrics in
                scrollContentOffsetY = metrics.offsetY
                scrollViewportHeight = metrics.viewportHeight
                scrollContentHeight = metrics.contentHeight
            }
        )
        .background(palette.listBackground)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: selection) { _, _ in
            cancelDrag()
            rowFrames.removeAll()
            scrollPosition.scrollTo(edge: .top)
        }
        .onChange(of: canReorder) { _, newValue in
            if !newValue {
                cancelDrag()
            }
        }
        .onDisappear {
            cancelDrag()
        }
    }

    @ViewBuilder
    private func presetRowsStack(
        items: [PresetInfo],
        canReorder: Bool,
        sourceIndex: Int?,
        palette: AcidScopePalette
    ) -> some View {
        ForEach(Array(items.enumerated()), id: \.element.id) { index, preset in
            let isDragging = canReorder && draggingPresetId == preset.id
            let showDropBefore = canReorder && isEffectiveDropSlot(index, sourceIndex: sourceIndex)
            let showDropAfter = canReorder && (index == items.count - 1) && isEffectiveDropSlot(items.count, sourceIndex: sourceIndex)

            presetRow(
                preset: preset,
                index: index,
                items: items,
                canReorder: canReorder,
                isDragging: isDragging,
                palette: palette
            )
            .onGeometryChange(
                for: CGRect.self,
                of: { proxy in
                    proxy.frame(in: .named(Self.playlistCoordinateSpace))
                },
                action: { frame in
                    if draggingPresetId == nil {
                        rowFrames[preset.id] = frame
                    }
                }
            )
            .overlay(alignment: .bottom) {
                if index < items.count - 1 && !isDragging {
                    Divider()
                        .overlay(palette.bezel.opacity(0.35))
                        .padding(.leading, 12)
                }
            }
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
            .offset(y: isDragging ? clampedDragOffsetY : 0)
            .zIndex(isDragging ? 10 : 0)
            .shadow(color: isDragging ? Color.black.opacity(0.28) : .clear, radius: isDragging ? 6 : 0, y: isDragging ? 3 : 0)
        }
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

    private func isEffectiveDropSlot(_ slot: Int, sourceIndex: Int?) -> Bool {
        guard let drop = dragDropIndex, let src = sourceIndex else { return false }
        return drop == slot && drop != src && drop != src + 1
    }

    private func presetFooterBar(shownCount: Int, canReorder: Bool, palette: AcidScopePalette) -> some View {
        HStack(spacing: 8) {
            Text("\(shownCount) presets shown (\(controller.presets.count) total)")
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
        let playable = playableCount(for: playlist)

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
        let sortedTags = selectedTags.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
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
                            selectedTags.remove(tag)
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
                    selectedTags.removeAll()
                }
                .buttonStyle(.borderless)
                .font(.caption2)
                .foregroundStyle(palette.secondaryText)

                Button {
                    activeSheet = .createPlaylist(initialPresetIds: filteredPresets.map(\.id))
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

    private func presetRow(
        preset: PresetInfo,
        index: Int,
        items: [PresetInfo],
        canReorder: Bool,
        isDragging: Bool,
        palette: AcidScopePalette
    ) -> some View {
        let isCurrent = controller.currentPreset?.id == preset.id
        let browsedPlaylist = selectedPlaylist
        let rowBackground: Color = isDragging
            ? palette.accent.opacity(0.20)
            : (isCurrent
               ? palette.accent.opacity(0.14)
               : (hoveredPresetId == preset.id && draggingPresetId == nil ? palette.controlFill.opacity(0.5) : Color.clear))

        return HStack(spacing: 10) {
            if canReorder {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.secondaryText.opacity(isDragging ? 1.0 : 0.75))
                    .frame(width: 24, height: 28)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        guard draggingPresetId == nil else { return }
                        if hovering {
                            NSCursor.openHand.set()
                        } else {
                            NSCursor.arrow.set()
                        }
                    }
                    .help("Drag to reorder")
            }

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

                HStack(spacing: 6) {
                    Text("\(preset.author ?? "Unknown") · \(preset.folder)")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)

                    ForEach(preset.tags, id: \.self) { tag in
                        let isFiltered = selectedTags.contains(tag)
                        Button {
                            toggleTagFilter(tag)
                        } label: {
                            Text("#\(tag)")
                                .font(.system(size: 9, weight: isFiltered ? .bold : .medium, design: .monospaced))
                                .foregroundStyle(isFiltered ? palette.accentForeground : palette.accent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(isFiltered ? palette.accent : palette.accent.opacity(0.14))
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Filter by #\(tag)")
                    }
                }

                if preset.isQuarantined, let reason = preset.quarantineReason, !reason.isEmpty {
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(palette.danger)
                        .lineLimit(1)
                        .help(reason)
                }
            }

            Spacer()

            Button {
                activeSheet = .editTags(preset.id)
            } label: {
                Image(systemName: preset.tags.isEmpty ? "tag" : "tag.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(preset.tags.isEmpty ? palette.secondaryText.opacity(0.7) : palette.accent)
            }
            .buttonStyle(.plain)
            .help("Edit Tags")

            if let browsedPlaylist {
                Button {
                    controller.removePresets([preset.id], fromPlaylist: browsedPlaylist.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(palette.secondaryText)
                }
                .buttonStyle(.plain)
                .help("Remove from \(browsedPlaylist.name)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(rowBackground)
        .overlay {
            if isDragging {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(palette.accent.opacity(0.8), lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.playlistCoordinateSpace))
                .onChanged { value in
                    handleDragChanged(preset: preset, value: value, items: items)
                }
                .onEnded { value in
                    handleDragEnded(preset: preset, value: value, items: items)
                },
            isEnabled: canReorder
        )
        .onTapGesture(count: 2) {
            guard draggingPresetId == nil else { return }
            let hard = NSEvent.modifierFlags.contains(.option)
            loadPresetInCurrentContext(id: preset.id, transition: hard ? .hard : .soft)
        }
        .onTapGesture(count: 1) {
            guard draggingPresetId == nil else { return }
            if NSEvent.modifierFlags.contains(.option) {
                loadPresetInCurrentContext(id: preset.id, transition: .hard)
            }
        }
        .onHover { hovering in
            if hovering {
                hoveredPresetId = preset.id
            } else if hoveredPresetId == preset.id {
                hoveredPresetId = nil
            }
        }
        .contextMenu {
            Button("Play (Queue)") {
                loadPresetInCurrentContext(id: preset.id, transition: .soft)
            }
            Button("Play (Immediately)") {
                loadPresetInCurrentContext(id: preset.id, transition: .hard)
            }
            Button(preset.isFavorite ? "Remove Favorite" : "Add Favorite") {
                controller.toggleFavorite(id: preset.id)
            }
            Button("Edit Tags…") {
                activeSheet = .editTags(preset.id)
            }
            Button("Copy API Name") {
                copyToPasteboard(preset.slug)
            }

            Menu("Add to Playlist") {
                ForEach(controller.playlists) { playlist in
                    let isMember = playlist.presetIds.contains(preset.id)
                    Button {
                        if isMember {
                            controller.removePresets([preset.id], fromPlaylist: playlist.id)
                        } else {
                            controller.addPresets([preset.id], toPlaylist: playlist.id)
                        }
                    } label: {
                        HStack {
                            Text(playlist.name)
                            if isMember {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
                if !controller.playlists.isEmpty {
                    Divider()
                }
                Button("New Playlist with Preset…") {
                    activeSheet = .createPlaylist(initialPresetIds: [preset.id])
                }
            }

            if let browsedPlaylist {
                Divider()
                if canReorder {
                    Button("Move Up") {
                        controller.moveVisiblePresets(
                            inPlaylist: browsedPlaylist.id,
                            visiblePresetIds: items.map(\.id),
                            fromOffsets: IndexSet(integer: index),
                            toOffset: max(0, index - 1)
                        )
                    }
                    .disabled(index == 0)

                    Button("Move Down") {
                        controller.moveVisiblePresets(
                            inPlaylist: browsedPlaylist.id,
                            visiblePresetIds: items.map(\.id),
                            fromOffsets: IndexSet(integer: index),
                            toOffset: min(items.count, index + 2)
                        )
                    }
                    .disabled(index >= items.count - 1)
                }
                Button("Remove from \"\(browsedPlaylist.name)\"", role: .destructive) {
                    controller.removePresets([preset.id], fromPlaylist: browsedPlaylist.id)
                }
            }

            if preset.isQuarantined {
                Divider()
                Button("Clear Quarantine") {
                    controller.unquarantinePreset(id: preset.id)
                }
            }
        }
    }

    // MARK: - Helpers

    private func loadPresetInCurrentContext(id: String, transition: TransitionType) {
        let playlistId: String?
        if case .playlist(let plId) = selection {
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

    private func handleDragChanged(preset: PresetInfo, value: DragGesture.Value, items: [PresetInfo]) {
        if draggingPresetId != preset.id {
            draggingPresetId = preset.id
            dragStartYInStack = value.startLocation.y
            NSCursor.closedHand.set()
        }
        latestReorderItems = items
        dragPointerYInStack = value.location.y
        dragLastPointerYInViewport = value.location.y - scrollContentOffsetY
        dragDropIndex = computeDropIndex(pointerY: dragPointerYInStack, items: items)
        updateAutoScroll()
    }

    private func handleDragEnded(preset: PresetInfo, value: DragGesture.Value, items: [PresetInfo]) {
        let dropIndex = computeDropIndex(pointerY: value.location.y, items: items)
        if let playlist = selectedPlaylist,
           let sourceIndex = items.firstIndex(where: { $0.id == preset.id }),
           dropIndex != sourceIndex && dropIndex != sourceIndex + 1 {
            controller.moveVisiblePresets(
                inPlaylist: playlist.id,
                visiblePresetIds: items.map(\.id),
                fromOffsets: IndexSet(integer: sourceIndex),
                toOffset: dropIndex
            )
        }
        cancelDrag()
    }

    private func computeDropIndex(pointerY: CGFloat, items: [PresetInfo]) -> Int {
        for (index, item) in items.enumerated() {
            if let frame = rowFrames[item.id], pointerY < frame.midY {
                return index
            }
        }
        return items.count
    }

    private func autoScrollDelta() -> CGFloat {
        let edgeThreshold: CGFloat = 36
        let maxStep: CGFloat = 10
        guard scrollViewportHeight > edgeThreshold * 2,
              scrollContentHeight > scrollViewportHeight else {
            return 0
        }
        if dragLastPointerYInViewport < edgeThreshold {
            let ratio = max(0, min(1, (edgeThreshold - dragLastPointerYInViewport) / edgeThreshold))
            return -max(1, maxStep * ratio)
        } else if dragLastPointerYInViewport > scrollViewportHeight - edgeThreshold {
            let distance = dragLastPointerYInViewport - (scrollViewportHeight - edgeThreshold)
            let ratio = max(0, min(1, distance / edgeThreshold))
            return max(1, maxStep * ratio)
        }
        return 0
    }

    private func updateAutoScroll() {
        let delta = autoScrollDelta()
        guard delta != 0 else {
            autoScrollTask?.cancel()
            autoScrollTask = nil
            return
        }
        guard autoScrollTask == nil else { return }
        autoScrollTask = Task { @MainActor in
            while !Task.isCancelled && draggingPresetId != nil {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, draggingPresetId != nil else { break }
                let step = autoScrollDelta()
                guard step != 0 else { break }
                let maxOffset = max(0, scrollContentHeight - scrollViewportHeight)
                let nextOffset = min(max(0, scrollContentOffsetY + step), maxOffset)
                guard abs(nextOffset - scrollContentOffsetY) >= 0.5 else { break }
                scrollPosition.scrollTo(y: nextOffset)
                dragPointerYInStack = dragLastPointerYInViewport + nextOffset
                dragDropIndex = computeDropIndex(pointerY: dragPointerYInStack, items: latestReorderItems)
            }
            autoScrollTask = nil
        }
    }

    private func cancelDrag() {
        autoScrollTask?.cancel()
        autoScrollTask = nil
        draggingPresetId = nil
        dragDropIndex = nil
        NSCursor.arrow.set()
    }

    private func toggleTagFilter(_ tag: String) {
        if selectedTags.contains(tag) {
            selectedTags.remove(tag)
        } else {
            selectedTags.insert(tag)
        }
    }

    private func copyToPasteboard(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private func playableCount(for playlist: PresetPlaylist) -> Int {
        let _ = controller.libraryRevision
        let validIds = Set(controller.presets.lazy.filter { !$0.isQuarantined }.map(\.id))
        return playlist.presetIds.filter { validIds.contains($0) }.count
    }
}

private struct ScrollMetrics: Equatable, Sendable {
    let offsetY: CGFloat
    let viewportHeight: CGFloat
    let contentHeight: CGFloat
}
