import AcidScopePresets
import AcidScopeProtocol
import AppKit
import Foundation

// MARK: - Presets, Playlists, Tags & Playback

extension AcidScopeAppController {
    func syncCurrentPresetState() {
        let newActivePlaylistId = presetManager.activePlaylistId
        if activePlaylistId != newActivePlaylistId {
            activePlaylistId = newActivePlaylistId
        }
        let newCurrentPreset = presetManager.currentPreset
        if currentPreset != newCurrentPreset {
            currentPreset = newCurrentPreset
        }
        syncNDIHUDBurnIn()
        syncWidgetState(scheduleThumbnail: true)
    }

    func syncPlaylistState() {
        let updatedPlaylists = presetManager.playlists
        playlists = updatedPlaylists
        activePlaylistId = presetManager.activePlaylistId
        playlistPlayableCounts = presetManager.playlistPlayableCounts()
        libraryRevision &+= 1
        syncNDIHUDBurnIn()
        syncWidgetState()
        if updatedPlaylists != lastBroadcastPlaylists {
            lastBroadcastPlaylists = updatedPlaylists
            broadcastWebSocketEvent(.playlistsUpdated(updatedPlaylists))
        }
    }

    func syncSinglePresetMutation(
        _ updated: PresetInfo,
        tagsChanged: Bool,
        quarantineChanged: Bool
    ) {
        if let idx = presetManager.index(of: updated.id), idx < presets.count, presets[idx].id == updated.id {
            presets[idx] = updated
        } else {
            presets = presetManager.list()
        }
        presetCount = presets.count
        favoritesCount = presetManager.favoritesCount
        if tagsChanged {
            availableTags = presetManager.allTags()
        }
        if quarantineChanged {
            playlistPlayableCounts = presetManager.playlistPlayableCounts()
        }
        if currentPreset?.id == updated.id {
            currentPreset = updated
            syncNDIHUDBurnIn()
        }
        libraryRevision &+= 1
        refreshCachedWidgetFavorites()
        syncWidgetState()
    }

    func applyLibrarySnapshot(_ snapshot: PresetLibrarySnapshot, force: Bool = false) {
        if !force && snapshot.generation < lastAppliedLibraryGeneration {
            return
        }
        lastAppliedLibraryGeneration = max(lastAppliedLibraryGeneration, snapshot.generation)
        presets = snapshot.presets
        presetCount = snapshot.presets.count
        favoritesCount = snapshot.favoritesCount
        folders = snapshot.folders
        folderSummaries = snapshot.folderSummaries
        userPresetFolders = snapshot.userFolders
        userPresetFolderInfos = snapshot.userFolderInfos
        playlists = snapshot.playlists
        playlistPlayableCounts = snapshot.playlistPlayableCounts
        activePlaylistId = snapshot.activePlaylistId
        availableTags = snapshot.availableTags
        currentPreset = snapshot.currentPreset
        libraryRevision &+= 1
        syncNDIHUDBurnIn()
        refreshCachedWidgetFavorites()
        syncWidgetState()
        if snapshot.playlists != lastBroadcastPlaylists {
            lastBroadcastPlaylists = snapshot.playlists
            broadcastWebSocketEvent(.playlistsUpdated(snapshot.playlists))
        }
    }

    public func rescanPresets() {
        _ = presetManager.rescan()
        applyLibrarySnapshot(presetManager.librarySnapshot(), force: true)
    }

    public func rescanPresetsAsync() {
        guard !isRescanningPresets else { return }
        isRescanningPresets = true
        let manager = presetManager
        Task.detached(priority: .userInitiated) { [weak self] in
            _ = manager.rescan()
            let snapshot = manager.librarySnapshot()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isRescanningPresets = false
                self.applyLibrarySnapshot(snapshot)
            }
        }
    }

    public func addPresetFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Preset Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        isRescanningPresets = true
        let manager = presetManager
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                // `addUserFolder` rescans and emits `onLibrarySnapshotChanged` once.
                _ = try await manager.addUserFolder(url)
                await MainActor.run { [weak self] in
                    self?.isRescanningPresets = false
                }
            } catch {
                let message = "Failed to add folder: \(error)"
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isRescanningPresets = false
                    self.lastError = message
                }
            }
        }
    }

    public func removePresetFolder(_ url: URL) {
        isRescanningPresets = true
        let manager = presetManager
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                // `removeUserFolder` rescans and emits `onLibrarySnapshotChanged` once.
                _ = try await manager.removeUserFolder(url)
                await MainActor.run { [weak self] in
                    self?.isRescanningPresets = false
                }
            } catch {
                let message = "Failed to remove folder: \(error)"
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isRescanningPresets = false
                    self.lastError = message
                }
            }
        }
    }

    public func selectPreset(
        id: String,
        playlistId: String? = nil,
        updateActivePlaylist: Bool = false,
        transition: TransitionType = .soft
    ) {
        if updateActivePlaylist {
            _ = presetManager.setActivePlaylist(id: playlistId)
        }
        guard let selected = presetManager.select(id: id) else {
            if updateActivePlaylist {
                syncPlaylistState()
            }
            return
        }
        if updateActivePlaylist {
            syncPlaylistState()
        }
        syncCurrentPresetState()
        renderCoordinator?.loadPreset(at: selected.url.path, transition: transition)
        triggerHUDToast()
        broadcastPresetChanged(transition: transition)
    }

    public func nextPreset(transition: TransitionType = .soft) {
        guard let selected = presetManager.next() else { return }
        syncCurrentPresetState()
        renderCoordinator?.loadPreset(at: selected.url.path, transition: transition)
        triggerHUDToast()
        broadcastPresetChanged(transition: transition)
    }

    public func previousPreset(transition: TransitionType = .soft) {
        guard let selected = presetManager.previous() else { return }
        syncCurrentPresetState()
        renderCoordinator?.loadPreset(at: selected.url.path, transition: transition)
        triggerHUDToast()
        broadcastPresetChanged(transition: transition)
    }

    @discardableResult
    public func randomPreset(
        favoritesOnly: Bool = false,
        playlistId: String? = nil,
        tag: String? = nil,
        transition: TransitionType = .soft
    ) -> Bool {
        guard let selected = presetManager.random(
            favoritesOnly: favoritesOnly,
            playlistId: playlistId,
            tag: tag
        ) else {
            return false
        }
        syncCurrentPresetState()
        renderCoordinator?.loadPreset(at: selected.url.path, transition: transition)
        triggerHUDToast()
        broadcastPresetChanged(transition: transition)
        return true
    }

    public func toggleFavorite(id: String? = nil) {
        guard let targetId = id ?? currentPreset?.id,
              let updated = presetManager.toggleFavorite(id: targetId) else { return }
        syncSinglePresetMutation(updated, tagsChanged: true, quarantineChanged: false)
        if targetId == currentPreset?.id {
            broadcastWebSocketEvent(.stateSnapshot(currentSnapshot()))
        }
    }

    public func unquarantinePreset(id: String) {
        guard let updated = presetManager.unquarantine(id: id) else { return }
        syncSinglePresetMutation(updated, tagsChanged: false, quarantineChanged: true)
    }

    @discardableResult
    public func createPlaylist(name: String, presetIds: [String] = []) -> PresetPlaylist? {
        guard let created = presetManager.createPlaylist(name: name, presetIds: presetIds) else { return nil }
        syncPlaylistState()
        return created
    }

    public func renamePlaylist(id: String, name: String) {
        guard presetManager.renamePlaylist(id: id, name: name) != nil else { return }
        syncPlaylistState()
    }

    @discardableResult
    public func duplicatePlaylist(id: String) -> PresetPlaylist? {
        guard let copy = presetManager.duplicatePlaylist(id: id) else { return nil }
        syncPlaylistState()
        return copy
    }

    public func deletePlaylist(id: String) {
        guard presetManager.deletePlaylist(id: id) else { return }
        syncPlaylistState()
    }

    public func addPresets(_ presetIds: [String], toPlaylist playlistId: String) {
        guard presetManager.addPresets(presetIds, toPlaylist: playlistId) != nil else { return }
        syncPlaylistState()
    }

    public func removePresets(_ presetIds: [String], fromPlaylist playlistId: String) {
        guard presetManager.removePresets(presetIds, fromPlaylist: playlistId) != nil else { return }
        syncPlaylistState()
    }

    public func setPlaylistPresets(playlistId: String, presetIds: [String]) {
        guard presetManager.setPlaylistPresets(playlistId: playlistId, presetIds: presetIds) != nil else { return }
        syncPlaylistState()
    }

    public func movePresets(inPlaylist playlistId: String, fromOffsets: IndexSet, toOffset: Int) {
        guard presetManager.movePresets(inPlaylist: playlistId, fromOffsets: fromOffsets, toOffset: toOffset) != nil else { return }
        syncPlaylistState()
    }

    public func moveVisiblePresets(
        inPlaylist playlistId: String,
        visiblePresetIds: [String],
        fromOffsets: IndexSet,
        toOffset: Int
    ) {
        guard presetManager.moveVisiblePresets(
            inPlaylist: playlistId,
            visiblePresetIds: visiblePresetIds,
            fromOffsets: fromOffsets,
            toOffset: toOffset
        ) != nil else { return }
        syncPlaylistState()
    }

    public func movePlaylists(fromOffsets: IndexSet, toOffset: Int) {
        guard presetManager.movePlaylists(fromOffsets: fromOffsets, toOffset: toOffset) else { return }
        syncPlaylistState()
    }

    public func activatePlaylist(id: String?, loadIfNeeded: Bool = true, transition: TransitionType = .soft) {
        guard presetManager.setActivePlaylist(id: id) else { return }
        syncPlaylistState()
        triggerHUDToast()
        var loadedNext = false
        if loadIfNeeded,
           let id,
           let playlist = presetManager.playlist(id: id) {
            let currentId = currentPreset?.id
            if currentId == nil || !playlist.presetIds.contains(currentId!) {
                nextPreset(transition: transition)
                loadedNext = true
            }
        }
        if !loadedNext {
            broadcastWebSocketEvent(.stateSnapshot(currentSnapshot()))
        }
    }

    public func setTags(_ tags: [String], for presetId: String) {
        guard let updated = presetManager.setTags(tags, for: presetId) else { return }
        syncSinglePresetMutation(updated, tagsChanged: true, quarantineChanged: false)
    }

    public func addTag(_ tag: String, to presetId: String) {
        guard let updated = presetManager.addTag(tag, to: presetId) else { return }
        syncSinglePresetMutation(updated, tagsChanged: true, quarantineChanged: false)
    }

    public func removeTag(_ tag: String, from presetId: String) {
        guard let updated = presetManager.removeTag(tag, from: presetId) else { return }
        syncSinglePresetMutation(updated, tagsChanged: true, quarantineChanged: false)
    }

    public func renameTag(from oldTag: String, to newTag: String) {
        guard presetManager.renameTag(from: oldTag, to: newTag) > 0 else { return }
        applyLibrarySnapshot(presetManager.librarySnapshot(), force: true)
    }

    public func deleteTag(_ tag: String) {
        guard presetManager.deleteTag(tag) > 0 else { return }
        applyLibrarySnapshot(presetManager.librarySnapshot(), force: true)
    }

    // MARK: - Playback

    public func mutatePlayback(_ mutate: (inout PlaybackState) -> Void) {
        var copy = playback
        mutate(&copy)
        updatePlayback { _ in copy }
    }

    public func updatePlayback(_ transform: (PlaybackState) -> PlaybackState) {
        let updated = transform(playback)
        playback = updated
        presetManager.isShuffled = updated.isShuffled
        renderCoordinator?.applyPlaybackState(updated)
        updateDisplaySleepAssertion()
        persistAppSettings()
        syncNDIHUDBurnIn()
        syncWidgetState()
        broadcastWebSocketEvent(.playbackUpdated(updated))
    }

    public func togglePause() {
        mutatePlayback { $0.isPaused.toggle() }
    }

    public func toggleLock() {
        mutatePlayback { $0.isPresetLocked.toggle() }
        triggerHUDToast()
    }

    public func toggleShuffle() {
        mutatePlayback { $0.isShuffled.toggle() }
    }
}
