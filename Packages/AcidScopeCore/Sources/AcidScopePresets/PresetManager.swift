import AcidScopeProtocol
import Foundation
import OSLog
import Synchronization

/// Hierarchical folder summary used by the folder filter menu and Library sidebar.
public struct PresetFolderInfo: Identifiable, Hashable, Sendable {
    public let path: String
    public let displayName: String
    public let depth: Int
    public let presetCount: Int
    public let isUserRoot: Bool
    public let rootURL: URL?

    public var id: String { path }

    public var parentPath: String? {
        guard let slash = path.lastIndex(of: "/") else { return nil }
        return String(path[..<slash])
    }

    public init(
        path: String,
        displayName: String,
        depth: Int,
        presetCount: Int,
        isUserRoot: Bool,
        rootURL: URL? = nil
    ) {
        self.path = path
        self.displayName = displayName
        self.depth = depth
        self.presetCount = presetCount
        self.isUserRoot = isUserRoot
        self.rootURL = rootURL
    }
}

/// Summary of a user-configured preset root folder for the Manage Folders UI.
public struct PresetUserFolderInfo: Identifiable, Hashable, Sendable {
    public let url: URL
    public let label: String
    public let presetCount: Int
    public let exists: Bool

    public var id: String { url.standardizedFileURL.path }

    public init(url: URL, label: String, presetCount: Int, exists: Bool) {
        self.url = url
        self.label = label
        self.presetCount = presetCount
        self.exists = exists
    }
}

/// Point-in-time snapshot of preset library data for atomic main-actor UI updates.
public struct PresetLibrarySnapshot: Sendable {
    public let generation: Int
    public let presets: [PresetInfo]
    public let folders: [String]
    public let folderSummaries: [PresetFolderInfo]
    public let userFolders: [URL]
    public let userFolderInfos: [PresetUserFolderInfo]
    public let playlists: [PresetPlaylist]
    public let activePlaylistId: String?
    public let availableTags: [TagSummary]
    public let currentPreset: PresetInfo?
    public let favoritesCount: Int
    public let playlistPlayableCounts: [String: Int]

    public init(
        generation: Int,
        presets: [PresetInfo],
        folders: [String],
        folderSummaries: [PresetFolderInfo],
        userFolders: [URL],
        userFolderInfos: [PresetUserFolderInfo],
        playlists: [PresetPlaylist],
        activePlaylistId: String?,
        availableTags: [TagSummary],
        currentPreset: PresetInfo?,
        favoritesCount: Int,
        playlistPlayableCounts: [String: Int]
    ) {
        self.generation = generation
        self.presets = presets
        self.folders = folders
        self.folderSummaries = folderSummaries
        self.userFolders = userFolders
        self.userFolderInfos = userFolderInfos
        self.playlists = playlists
        self.activePlaylistId = activePlaylistId
        self.availableTags = availableTags
        self.currentPreset = currentPreset
        self.favoritesCount = favoritesCount
        self.playlistPlayableCounts = playlistPlayableCounts
    }
}

/// Manages recursive `.milk` preset indexing, stable SHA-256 IDs, favorites, quarantine,
/// shuffle/history/playlist navigation, serialized persistence, and live `FSEvents` watching.
///
/// Key architectural guarantees:
/// - Disk scanning (`PresetScanner`) runs completely outside `stateBox`, then merges against the
///   *live* `state.store` inside a single lock acquisition so concurrent mutations are never clobbered.
/// - Navigation (`select`/`next`/`previous`/`random`) and tag/favorite edits execute inside a single
///   lock acquisition (zero TOCTOU / double-locking).
/// - Supports streaming pagination (`listPage(...)`) without copying skipped rows.
public final class PresetManager: @unchecked Sendable {
    public static let favoriteTag = "favorite"
    private static let logger = Logger(subsystem: "com.acidscope.mac", category: "presets")

    private struct Entry {
        var info: PresetInfo
        var fileURL: URL
        var searchText: String
    }

    private struct State {
        var entries: [Entry] = []
        var byId: [String: Int] = [:]
        var pathToId: [String: String] = [:]
        var slugToId: [String: String] = [:]
        var userFolderRecords: [PresetScanner.UserFolderRecord] = []
        var favoritesCount: Int = 0
        var snapshotGeneration: Int = 0
        var history: [String] = []
        var historyIndex: Int = -1
        var currentPresetId: String?
        var isShuffled: Bool = false
        var activePersistentFolders: [String: URL] = [:]
        var store: PresetLibraryStoreData
    }

    private struct Callbacks: Sendable {
        var onLibraryChanged: (@Sendable ([PresetInfo]) -> Void)?
        var onLibrarySnapshotChanged: (@Sendable (PresetLibrarySnapshot) -> Void)?
    }

    private let bundledFolder: URL?
    private let storeWriter: PresetStoreWriter
    private let accessProvider: any PresetFolderAccessProvider
    private let stateBox: Mutex<State>
    private let callbacksBox = Mutex<Callbacks>(Callbacks())
    private var watcher: PresetFileWatcher?

    public var onLibraryChanged: (@Sendable ([PresetInfo]) -> Void)? {
        get { callbacksBox.withLock { $0.onLibraryChanged } }
        set { callbacksBox.withLock { $0.onLibraryChanged = newValue } }
    }

    public var onLibrarySnapshotChanged: (@Sendable (PresetLibrarySnapshot) -> Void)? {
        get { callbacksBox.withLock { $0.onLibrarySnapshotChanged } }
        set { callbacksBox.withLock { $0.onLibrarySnapshotChanged = newValue } }
    }

    public init(
        bundledFolder: URL?,
        storeURL: URL = PresetStore.defaultStoreURL(),
        accessProvider: (any PresetFolderAccessProvider)? = nil,
        enableFileWatcher: Bool = true,
        asyncPersistence: Bool = false
    ) {
        self.bundledFolder = bundledFolder?.standardizedFileURL
        self.storeWriter = PresetStoreWriter(storeURL: storeURL, asyncMode: asyncPersistence)

        var loaded = PresetStore.load(from: storeURL)
        PlaylistController.ensureUniqueSlugs(in: &loaded.playlists)
        let initialFolderURLs = PresetScanner.deduplicatedFolderURLs(
            loaded.userFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
        )
        self.accessProvider = accessProvider ?? DirectPresetFolderAccessProvider(
            initialFolders: initialFolderURLs
        )
        let initialRecords = PresetScanner.initialUserFolderRecords(
            bundledFolder: self.bundledFolder,
            folders: self.accessProvider.currentFolders()
        )
        self.stateBox = Mutex(State(userFolderRecords: initialRecords, store: loaded))

        if enableFileWatcher {
            self.watcher = PresetFileWatcher { [weak self] in
                guard let self else { return }
                _ = self.rescan()
                self.notifyLibraryChanged()
            }
        }
    }

    deinit {
        watcher?.stop()
        storeWriter.flush()
        let active = stateBox.withLock { state -> [URL] in
            let urls = Array(state.activePersistentFolders.values)
            state.activePersistentFolders.removeAll()
            return urls
        }
        for url in active {
            accessProvider.endPersistentAccess(for: url)
        }
    }

    /// Blocks until any queued background persistence writes have completed atomically on disk.
    public func flushPersistence() {
        storeWriter.flush()
    }

    private func notifyLibraryChanged() {
        let callbacks = callbacksBox.withLock { ($0.onLibrarySnapshotChanged, $0.onLibraryChanged) }
        if let onSnap = callbacks.0 {
            let snap = librarySnapshot()
            onSnap(snap)
            callbacks.1?(snap.presets)
        } else if let onList = callbacks.1 {
            onList(list())
        }
    }

    // MARK: - Discovery & Rescan

    public var userFolders: [URL] {
        accessProvider.currentFolders()
    }

    public var totalCount: Int {
        stateBox.withLock { $0.entries.count }
    }

    public var favoritesCount: Int {
        stateBox.withLock { $0.favoritesCount }
    }

    public var currentPreset: PresetInfo? {
        stateBox.withLock { state in
            guard let id = state.currentPresetId, let idx = state.byId[id] else { return nil }
            return state.entries[idx].info
        }
    }

    public var historyIndex: Int {
        stateBox.withLock { $0.historyIndex }
    }

    public var isShuffled: Bool {
        get { stateBox.withLock { $0.isShuffled } }
        set { stateBox.withLock { $0.isShuffled = newValue } }
    }

    @discardableResult
    public func rescan() -> PresetRescanResponse {
        // Perform pure filesystem enumeration outside the lock so UI/API readers stay unblocked.
        let scanOutput = PresetScanner.scan(
            bundledFolder: bundledFolder,
            accessProvider: accessProvider
        )

        // Merge scanned files against the CURRENT `state.store` inside the lock so concurrent
        // favorite/tag/quarantine edits that landed during disk scanning are never clobbered.
        let (totalCount, addedCount) = stateBox.withLock { state -> (Int, Int) in
            let previousIds = Set(state.byId.keys)
            var entries: [Entry] = []
            var byId: [String: Int] = [:]
            var pathToId: [String: String] = [:]
            var slugToId: [String: String] = [:]
            var usedSlugs = Set<String>()
            var favoritesCount = 0

            entries.reserveCapacity(scanOutput.files.count)
            byId.reserveCapacity(scanOutput.files.count)
            pathToId.reserveCapacity(scanOutput.files.count)
            slugToId.reserveCapacity(scanOutput.files.count)
            usedSlugs.reserveCapacity(scanOutput.files.count)

            var added = 0
            for (idx, file) in scanOutput.files.enumerated() {
                let quarantineReason = state.store.quarantined[file.id]
                var tags = state.store.tagsByPresetId[file.id].map(PresetScanner.normalizeTags) ?? []
                let isFavorite = state.store.favoriteIds.contains(file.id) || tags.contains(Self.favoriteTag)
                if isFavorite && !tags.contains(Self.favoriteTag) {
                    tags = PresetScanner.normalizeTags(tags + [Self.favoriteTag])
                }

                let baseSlug = AcidScopeSlug.make(from: file.title, fallback: "preset-\(file.id.prefix(8))")
                let uniqueSlug = AcidScopeSlug.unique(base: baseSlug, existing: usedSlugs)
                usedSlugs.insert(uniqueSlug)

                let info = PresetInfo(
                    id: file.id,
                    slug: uniqueSlug,
                    title: file.title,
                    author: file.author,
                    folder: file.folder,
                    fileName: file.fileName,
                    isFavorite: isFavorite,
                    isQuarantined: quarantineReason != nil,
                    quarantineReason: quarantineReason,
                    tags: tags
                )

                entries.append(
                    Entry(
                        info: info,
                        fileURL: file.fileURL,
                        searchText: PresetScanner.makeSearchText(for: info)
                    )
                )
                if isFavorite { favoritesCount += 1 }
                byId[file.id] = idx
                pathToId[file.fileURL.path] = file.id
                slugToId[uniqueSlug] = file.id
                if !previousIds.contains(file.id) {
                    added += 1
                }
            }

            state.entries = entries
            state.byId = byId
            state.pathToId = pathToId
            state.slugToId = slugToId
            state.userFolderRecords = scanOutput.userFolderRecords
            state.favoritesCount = favoritesCount
            state.snapshotGeneration &+= 1

            if let current = state.currentPresetId, byId[current] == nil {
                state.currentPresetId = entries.first { !$0.info.isQuarantined }?.info.id
            }

            return (entries.count, added)
        }

        updateWatchedDirectories(for: scanOutput.configuredUserFolders)
        return PresetRescanResponse(totalCount: totalCount, addedCount: addedCount)
    }

    private func updateWatchedDirectories(for folders: [URL]) {
        guard let watcher else { return }
        let desired = Dictionary(
            folders.map { ($0.standardizedFileURL.path, PresetScanner.normalizedFolderURL($0)) },
            uniquingKeysWith: { first, _ in first }
        )
        let currentPaths = stateBox.withLock { Set($0.activePersistentFolders.keys) }
        let desiredPaths = Set(desired.keys)

        let toRemove = currentPaths.subtracting(desiredPaths)
        var removedURLs: [URL] = []
        if !toRemove.isEmpty {
            removedURLs = stateBox.withLock { state in
                toRemove.compactMap { state.activePersistentFolders.removeValue(forKey: $0) }
            }
        }
        for url in removedURLs {
            accessProvider.endPersistentAccess(for: url)
        }

        let toAdd = desiredPaths.subtracting(currentPaths)
        var newlyAccessed: [String: URL] = [:]
        for path in toAdd {
            if let folder = desired[path],
               let accessible = accessProvider.beginPersistentAccess(to: folder) {
                newlyAccessed[path] = accessible
            }
        }

        let watchedURLs = stateBox.withLock { state -> [URL] in
            for (path, url) in newlyAccessed {
                state.activePersistentFolders[path] = url
            }
            return state.activePersistentFolders.keys.sorted().compactMap { state.activePersistentFolders[$0] }
        }
        watcher.watch(directories: watchedURLs)
    }

    public func addUserFolder(_ url: URL) async throws -> PresetRescanResponse {
        let normalized = PresetScanner.normalizedFolderURL(url)
        try await accessProvider.addFolder(normalized)
        let (snapshot, generation) = stateBox.withLock { state -> (PresetLibraryStoreData, Int) in
            if !state.store.userFolders.contains(where: { PresetScanner.normalizedFolderPath($0) == normalized.path }) {
                state.store.userFolders.append(normalized.path)
            }
            state.snapshotGeneration &+= 1
            return (state.store, state.snapshotGeneration)
        }
        storeWriter.save(snapshot, generation: generation)
        let result = rescan()
        notifyLibraryChanged()
        return result
    }

    public func removeUserFolder(_ url: URL) async throws -> PresetRescanResponse {
        let normalized = PresetScanner.normalizedFolderURL(url)
        try await accessProvider.removeFolder(normalized)
        let (snapshot, generation) = stateBox.withLock { state -> (PresetLibraryStoreData, Int) in
            state.store.userFolders.removeAll { PresetScanner.normalizedFolderPath($0) == normalized.path }
            state.snapshotGeneration &+= 1
            return (state.store, state.snapshotGeneration)
        }
        storeWriter.save(snapshot, generation: generation)
        let result = rescan()
        notifyLibraryChanged()
        return result
    }

    // MARK: - Queries & Streaming Pagination

    public func folderSummaries() -> [PresetFolderInfo] {
        stateBox.withLock { state in
            let countsByPath = Self.recursiveFolderCounts(for: state.entries)
            return Self.folderSummariesLocked(in: state, countsByPath: countsByPath)
        }
    }

    public func folders() -> [String] {
        folderSummaries().map(\.path)
    }

    public func userFolderInfos() -> [PresetUserFolderInfo] {
        stateBox.withLock { state in
            let countsByPath = Self.recursiveFolderCounts(for: state.entries)
            return Self.userFolderInfosLocked(in: state, countsByPath: countsByPath)
        }
    }

    public func allTags() -> [TagSummary] {
        stateBox.withLock { Self.computeTagsLocked(in: $0) }
    }

    public func playlistPlayableCounts() -> [String: Int] {
        stateBox.withLock { Self.computePlaylistPlayableCountsLocked(in: $0) }
    }

    public func librarySnapshot() -> PresetLibrarySnapshot {
        let currentUserFolders = accessProvider.currentFolders()
        return stateBox.withLock { state in
            let presets = state.entries.map(\.info)
            let countsByPath = Self.recursiveFolderCounts(for: state.entries)
            let folderSummaries = Self.folderSummariesLocked(in: state, countsByPath: countsByPath)
            let userFolderInfos = Self.userFolderInfosLocked(in: state, countsByPath: countsByPath)
            let playlists = state.store.playlists
            let activePlaylistId = state.store.activePlaylistId.flatMap { activeId in
                playlists.contains(where: { $0.id == activeId }) ? activeId : nil
            }
            let currentPreset = state.currentPresetId.flatMap { id in
                state.byId[id].map { state.entries[$0].info }
            }
            return PresetLibrarySnapshot(
                generation: state.snapshotGeneration,
                presets: presets,
                folders: folderSummaries.map(\.path),
                folderSummaries: folderSummaries,
                userFolders: currentUserFolders,
                userFolderInfos: userFolderInfos,
                playlists: playlists,
                activePlaylistId: activePlaylistId,
                availableTags: Self.computeTagsLocked(in: state),
                currentPreset: currentPreset,
                favoritesCount: state.favoritesCount,
                playlistPlayableCounts: Self.computePlaylistPlayableCountsLocked(in: state)
            )
        }
    }

    public func list(
        query: String? = nil,
        folder: String? = nil,
        favoritesOnly: Bool = false,
        tag: String? = nil,
        tags: Set<String> = [],
        playlistId: String? = nil
    ) -> [PresetInfo] {
        listPage(
            query: query,
            folder: folder,
            favoritesOnly: favoritesOnly,
            tag: tag,
            tags: tags,
            playlistId: playlistId,
            limit: Int.max,
            offset: 0
        ).items
    }

    /// Streaming filtered & paginated query that only materializes `[PresetInfo]` items
    /// falling within `[offset ..< offset + limit]`, avoiding full-library array copies for REST pagination.
    public func listPage(
        query: String? = nil,
        folder: String? = nil,
        favoritesOnly: Bool = false,
        tag: String? = nil,
        tags: Set<String> = [],
        playlistId: String? = nil,
        limit: Int = 50,
        offset: Int = 0
    ) -> PresetListResponse {
        let clampedOffset = max(0, offset)
        let clampedLimit = max(0, limit)
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        var requiredTags = Set(tags.compactMap(PresetScanner.normalizeTag))
        if let singleTag = tag.flatMap(PresetScanner.normalizeTag) {
            requiredTags.insert(singleTag)
        }
        let hasFolderFilter = !(folder?.isEmpty ?? true)
        let hasPlaylistFilter = !(playlistId?.isEmpty ?? true)
        let hasAnyFilter = !trimmedQuery.isEmpty || hasFolderFilter || favoritesOnly || !requiredTags.isEmpty || hasPlaylistFilter

        return stateBox.withLock { state in
            if !hasAnyFilter {
                let total = state.entries.count
                guard clampedLimit > 0, clampedOffset < total else {
                    return PresetListResponse(items: [], totalCount: total, limit: clampedLimit, offset: clampedOffset)
                }
                let end = clampedOffset + min(max(0, total - clampedOffset), clampedLimit)
                var page: [PresetInfo] = []
                page.reserveCapacity(end - clampedOffset)
                for idx in clampedOffset..<end {
                    page.append(state.entries[idx].info)
                }
                return PresetListResponse(items: page, totalCount: total, limit: clampedLimit, offset: clampedOffset)
            }

            func matches(_ entry: Entry) -> Bool {
                let info = entry.info
                if favoritesOnly && !info.isFavorite { return false }
                if let folder, !folder.isEmpty, !PresetScanner.folder(info.folder, matches: folder) { return false }
                if !requiredTags.isEmpty && !requiredTags.allSatisfy({ info.tags.contains($0) }) {
                    return false
                }
                if !trimmedQuery.isEmpty && !entry.searchText.contains(trimmedQuery) {
                    return false
                }
                return true
            }

            var matchedCount = 0
            var page: [PresetInfo] = []
            if clampedLimit < Int.max {
                page.reserveCapacity(min(clampedLimit, 256))
            }

            if let playlistId, !playlistId.isEmpty {
                guard let resolvedId = Self.resolvePlaylistIdLocked(playlistId, in: state),
                      let playlist = state.store.playlists.first(where: { $0.id == resolvedId }) else {
                    return PresetListResponse(items: [], totalCount: 0, limit: clampedLimit, offset: clampedOffset)
                }
                for id in playlist.presetIds {
                    guard let idx = state.byId[id] else { continue }
                    let entry = state.entries[idx]
                    if matches(entry) {
                        if matchedCount >= clampedOffset && page.count < clampedLimit {
                            page.append(entry.info)
                        }
                        matchedCount += 1
                    }
                }
            } else {
                for entry in state.entries {
                    if matches(entry) {
                        if matchedCount >= clampedOffset && page.count < clampedLimit {
                            page.append(entry.info)
                        }
                        matchedCount += 1
                    }
                }
            }

            return PresetListResponse(items: page, totalCount: matchedCount, limit: clampedLimit, offset: clampedOffset)
        }
    }

    public func resolvePresetId(_ idOrSlug: String) -> String? {
        stateBox.withLock { Self.resolvePresetIdLocked(idOrSlug, in: $0) }
    }

    public func preset(id: String) -> PresetInfo? {
        stateBox.withLock { state in
            guard let idx = state.byId[id] else { return nil }
            return state.entries[idx].info
        }
    }

    public func index(of presetId: String) -> Int? {
        stateBox.withLock { $0.byId[presetId] }
    }

    public func preset(matching idOrSlug: String) -> PresetInfo? {
        stateBox.withLock { state in
            guard let id = Self.resolvePresetIdLocked(idOrSlug, in: state),
                  let idx = state.byId[id] else {
                return nil
            }
            return state.entries[idx].info
        }
    }

    public func resolvePlaylistId(_ idOrSlug: String) -> String? {
        stateBox.withLock { Self.resolvePlaylistIdLocked(idOrSlug, in: $0) }
    }

    public func playlist(matching idOrSlug: String) -> PresetPlaylist? {
        stateBox.withLock { state in
            guard let id = Self.resolvePlaylistIdLocked(idOrSlug, in: state) else { return nil }
            return state.store.playlists.first { $0.id == id }
        }
    }

    public func fileURL(for presetId: String) -> URL? {
        stateBox.withLock { state in
            guard let resolvedId = Self.resolvePresetIdLocked(presetId, in: state),
                  let idx = state.byId[resolvedId] else { return nil }
            return state.entries[idx].fileURL
        }
    }

    // MARK: - Playlists

    public var playlists: [PresetPlaylist] {
        stateBox.withLock { $0.store.playlists }
    }

    public var activePlaylistId: String? {
        stateBox.withLock { state in
            guard let activeId = state.store.activePlaylistId,
                  state.store.playlists.contains(where: { $0.id == activeId }) else {
                return nil
            }
            return activeId
        }
    }

    public var activePlaylist: PresetPlaylist? {
        stateBox.withLock { state in
            guard let activeId = state.store.activePlaylistId else { return nil }
            return state.store.playlists.first { $0.id == activeId }
        }
    }

    public func playlist(id: String) -> PresetPlaylist? {
        playlist(matching: id)
    }

    @discardableResult
    public func createPlaylist(name: String, presetIds: [String] = []) -> PresetPlaylist? {
        mutateStore { state in
            PlaylistController.create(name: name, presetIds: presetIds, in: &state.store.playlists)
        }
    }

    @discardableResult
    public func renamePlaylist(id: String, name: String) -> PresetPlaylist? {
        mutateStore { state in
            PlaylistController.rename(id: id, name: name, in: &state.store.playlists)
        }
    }

    @discardableResult
    public func duplicatePlaylist(id: String, newName: String? = nil) -> PresetPlaylist? {
        mutateStore { state in
            PlaylistController.duplicate(id: id, newName: newName, in: &state.store.playlists)
        }
    }

    @discardableResult
    public func deletePlaylist(id: String) -> Bool {
        let didDelete: Bool? = mutateStore { state in
            PlaylistController.delete(id: id, in: &state.store.playlists, activePlaylistId: &state.store.activePlaylistId) ? true : nil
        }
        return didDelete ?? false
    }

    @discardableResult
    public func setPlaylistPresets(playlistId: String, presetIds: [String]) -> PresetPlaylist? {
        mutateStore { state in
            PlaylistController.setPresets(playlistId: playlistId, presetIds: presetIds, in: &state.store.playlists)
        }
    }

    @discardableResult
    public func addPresets(_ presetIds: [String], toPlaylist playlistId: String) -> PresetPlaylist? {
        mutateStore { state in
            PlaylistController.addPresets(presetIds, to: playlistId, in: &state.store.playlists)
        }
    }

    @discardableResult
    public func removePresets(_ presetIds: [String], fromPlaylist playlistId: String) -> PresetPlaylist? {
        mutateStore { state in
            PlaylistController.removePresets(Set(presetIds), from: playlistId, in: &state.store.playlists)
        }
    }

    @discardableResult
    public func movePresets(inPlaylist playlistId: String, fromOffsets: IndexSet, toOffset: Int) -> PresetPlaylist? {
        mutateStore { state in
            PlaylistController.movePresets(in: playlistId, fromOffsets: fromOffsets, toOffset: toOffset, in: &state.store.playlists)
        }
    }

    @discardableResult
    public func moveVisiblePresets(
        inPlaylist playlistId: String,
        visiblePresetIds: [String],
        fromOffsets: IndexSet,
        toOffset: Int
    ) -> PresetPlaylist? {
        mutateStore { state in
            PlaylistController.moveVisiblePresets(
                in: playlistId,
                visiblePresetIds: visiblePresetIds,
                fromOffsets: fromOffsets,
                toOffset: toOffset,
                in: &state.store.playlists
            )
        }
    }

    @discardableResult
    public func movePlaylists(fromOffsets: IndexSet, toOffset: Int) -> Bool {
        let moved: Bool? = mutateStore { state in
            PlaylistController.movePlaylists(fromOffsets: fromOffsets, toOffset: toOffset, in: &state.store.playlists) ? true : nil
        }
        return moved ?? false
    }

    @discardableResult
    public func setActivePlaylist(id: String?) -> Bool {
        let updated: Bool? = mutateStore { state in
            if let id {
                guard let resolvedId = Self.resolvePlaylistIdLocked(id, in: state) else { return nil }
                state.store.activePlaylistId = resolvedId
            } else {
                state.store.activePlaylistId = nil
            }
            return true
        }
        return updated ?? false
    }

    private func mutateStore<Result>(_ body: (inout State) -> Result?) -> Result? {
        let outcome = stateBox.withLock { state -> (Result, PresetLibraryStoreData, Int)? in
            guard let result = body(&state) else { return nil }
            state.snapshotGeneration &+= 1
            return (result, state.store, state.snapshotGeneration)
        }
        guard let (result, storeSnapshot, generation) = outcome else { return nil }
        storeWriter.save(storeSnapshot, generation: generation)
        return result
    }

    // MARK: - Single-Lock Navigation & Selection (Zero TOCTOU)

    @discardableResult
    public func select(id: String, recordHistory: Bool = true) -> (info: PresetInfo, url: URL)? {
        stateBox.withLock { state in
            Self.selectLocked(idOrSlug: id, recordHistory: recordHistory, in: &state)
        }
    }

    @discardableResult
    public func next() -> (info: PresetInfo, url: URL)? {
        stateBox.withLock { state -> (info: PresetInfo, url: URL)? in
            if let playlist = Self.activePlaylistLocked(in: state) {
                let playableIds = Self.playlistPlayableIdsLocked(playlist, in: state)
                guard !playableIds.isEmpty else { return nil }
                let playableSet = Set(playableIds)

                if state.historyIndex + 1 < state.history.count {
                    var idx = state.historyIndex + 1
                    while idx < state.history.count {
                        let nextHistId = state.history[idx]
                        if playableSet.contains(nextHistId) {
                            state.historyIndex = idx
                            return Self.selectResolvedLocked(id: nextHistId, recordHistory: false, in: &state)
                        }
                        idx += 1
                    }
                }
                guard let chosen = PlaylistController.nextPresetId(
                    currentId: state.currentPresetId,
                    isShuffled: state.isShuffled,
                    playableIds: playableIds
                ) else {
                    return nil
                }
                return Self.selectResolvedLocked(id: chosen, recordHistory: true, in: &state)
            }

            let count = state.entries.count
            guard count > 0 else { return nil }

            if state.historyIndex + 1 < state.history.count {
                var idx = state.historyIndex + 1
                while idx < state.history.count {
                    let nextHistId = state.history[idx]
                    if Self.isPlayableLocked(nextHistId, in: state) {
                        state.historyIndex = idx
                        return Self.selectResolvedLocked(id: nextHistId, recordHistory: false, in: &state)
                    }
                    idx += 1
                }
            }

            if state.isShuffled && count > 1 {
                guard let chosen = Self.randomPlayableLibraryIdLocked(in: state, excludingCurrent: true) else {
                    return nil
                }
                return Self.selectResolvedLocked(id: chosen, recordHistory: true, in: &state)
            }

            let startIndex: Int
            if let currentId = state.currentPresetId, let currentIndex = state.byId[currentId] {
                startIndex = (currentIndex + 1) % count
            } else {
                startIndex = 0
            }
            for step in 0..<count {
                let candidate = state.entries[(startIndex + step) % count].info
                if !candidate.isQuarantined {
                    return Self.selectResolvedLocked(id: candidate.id, recordHistory: true, in: &state)
                }
            }
            return nil
        }
    }

    @discardableResult
    public func previous() -> (info: PresetInfo, url: URL)? {
        stateBox.withLock { state -> (info: PresetInfo, url: URL)? in
            if let playlist = Self.activePlaylistLocked(in: state) {
                let playableIds = Self.playlistPlayableIdsLocked(playlist, in: state)
                guard !playableIds.isEmpty else { return nil }
                let playableSet = Set(playableIds)

                var idx = state.historyIndex - 1
                while idx >= 0 {
                    let candidateId = state.history[idx]
                    if playableSet.contains(candidateId) {
                        state.historyIndex = idx
                        return Self.selectResolvedLocked(id: candidateId, recordHistory: false, in: &state)
                    }
                    idx -= 1
                }
                guard let chosen = PlaylistController.previousPresetId(
                    currentId: state.currentPresetId,
                    playableIds: playableIds
                ) else {
                    return nil
                }
                return Self.selectResolvedLocked(id: chosen, recordHistory: true, in: &state)
            }

            let count = state.entries.count
            guard count > 0 else { return nil }

            var idx = state.historyIndex - 1
            while idx >= 0 {
                let candidateId = state.history[idx]
                if Self.isPlayableLocked(candidateId, in: state) {
                    state.historyIndex = idx
                    return Self.selectResolvedLocked(id: candidateId, recordHistory: false, in: &state)
                }
                idx -= 1
            }

            let startIndex: Int
            if let currentId = state.currentPresetId, let currentIndex = state.byId[currentId] {
                startIndex = (currentIndex - 1 + count) % count
            } else {
                startIndex = count - 1
            }
            for step in 0..<count {
                let candidate = state.entries[(startIndex - step + count) % count].info
                if !candidate.isQuarantined {
                    return Self.selectResolvedLocked(id: candidate.id, recordHistory: true, in: &state)
                }
            }
            return nil
        }
    }

    @discardableResult
    public func random(favoritesOnly: Bool = false, playlistId: String? = nil, tag: String? = nil) -> (info: PresetInfo, url: URL)? {
        let normalizedTag = tag.flatMap(PresetScanner.normalizeTag)
        return stateBox.withLock { state -> (info: PresetInfo, url: URL)? in
            let chosenId: String?
            if let playlist = Self.activePlaylistLocked(in: state, overrideId: playlistId) {
                var candidates: [String] = []
                candidates.reserveCapacity(playlist.presetIds.count)
                for id in playlist.presetIds {
                    guard let idx = state.byId[id] else { continue }
                    let info = state.entries[idx].info
                    if info.isQuarantined { continue }
                    if favoritesOnly && !info.isFavorite { continue }
                    if let normalizedTag, !info.tags.contains(normalizedTag) { continue }
                    candidates.append(id)
                }
                if candidates.count > 1, let cur = state.currentPresetId {
                    chosenId = candidates.filter { $0 != cur }.randomElement()
                } else {
                    chosenId = candidates.randomElement()
                }
            } else if !favoritesOnly && normalizedTag == nil {
                chosenId = Self.randomPlayableLibraryIdLocked(in: state, excludingCurrent: true)
            } else {
                var candidates: [String] = []
                for entry in state.entries {
                    let info = entry.info
                    if info.isQuarantined { continue }
                    if favoritesOnly && !info.isFavorite { continue }
                    if let normalizedTag, !info.tags.contains(normalizedTag) { continue }
                    candidates.append(info.id)
                }
                if candidates.count > 1, let cur = state.currentPresetId {
                    chosenId = candidates.filter { $0 != cur }.randomElement()
                } else {
                    chosenId = candidates.randomElement()
                }
            }

            guard let chosenId else { return nil }
            return Self.selectResolvedLocked(id: chosenId, recordHistory: true, in: &state)
        }
    }

    // MARK: - Single-Lock Tags, Favorites & Quarantine

    @discardableResult
    public func setTags(_ tags: [String], for presetId: String) -> PresetInfo? {
        let normalized = PresetScanner.normalizeTags(tags)
        return mutateStore { state in
            Self.applyTagsLocked(normalized, to: presetId, in: &state)
        }
    }

    @discardableResult
    public func addTag(_ tag: String, to presetId: String) -> PresetInfo? {
        guard let normalized = PresetScanner.normalizeTag(tag) else { return nil }
        return mutateStore { state in
            guard let idx = state.byId[presetId] else { return nil }
            let nextTags = PresetScanner.normalizeTags(state.entries[idx].info.tags + [normalized])
            return Self.applyTagsLocked(nextTags, to: presetId, in: &state)
        }
    }

    @discardableResult
    public func removeTag(_ tag: String, from presetId: String) -> PresetInfo? {
        guard let normalized = PresetScanner.normalizeTag(tag) else { return nil }
        return mutateStore { state in
            guard let idx = state.byId[presetId] else { return nil }
            let nextTags = state.entries[idx].info.tags.filter { $0 != normalized }
            return Self.applyTagsLocked(nextTags, to: presetId, in: &state)
        }
    }

    @discardableResult
    public func renameTag(from oldTag: String, to newTag: String) -> Int {
        guard let oldNormalized = PresetScanner.normalizeTag(oldTag),
              let newNormalized = PresetScanner.normalizeTag(newTag),
              oldNormalized != newNormalized else {
            return 0
        }
        let count: Int? = mutateStore { state in
            var modifiedIds = Set<String>()

            for idx in state.entries.indices {
                let info = state.entries[idx].info
                if info.tags.contains(oldNormalized) {
                    let mapped = PresetScanner.normalizeTags(info.tags.map { $0 == oldNormalized ? newNormalized : $0 })
                    _ = Self.applyTagsLocked(mapped, to: info.id, in: &state)
                    modifiedIds.insert(info.id)
                }
            }

            for (presetId, storedTags) in state.store.tagsByPresetId {
                let normalizedStored = PresetScanner.normalizeTags(storedTags)
                if normalizedStored.contains(oldNormalized) {
                    let mapped = PresetScanner.normalizeTags(normalizedStored.map { $0 == oldNormalized ? newNormalized : $0 })
                    state.store.tagsByPresetId[presetId] = mapped
                    if mapped.contains(Self.favoriteTag) {
                        state.store.favoriteIds.insert(presetId)
                    } else {
                        state.store.favoriteIds.remove(presetId)
                    }
                    modifiedIds.insert(presetId)
                }
            }

            if oldNormalized == Self.favoriteTag && !state.store.favoriteIds.isEmpty {
                for favId in state.store.favoriteIds where !modifiedIds.contains(favId) {
                    let existingStored = state.store.tagsByPresetId[favId] ?? []
                    let mapped = PresetScanner.normalizeTags(existingStored + [newNormalized])
                    state.store.tagsByPresetId[favId] = mapped
                    modifiedIds.insert(favId)
                }
                state.store.favoriteIds.removeAll()
            }

            return modifiedIds.isEmpty ? nil : modifiedIds.count
        }
        return count ?? 0
    }

    @discardableResult
    public func deleteTag(_ tag: String) -> Int {
        guard let normalized = PresetScanner.normalizeTag(tag) else { return 0 }
        let count: Int? = mutateStore { state in
            var modifiedIds = Set<String>()

            for idx in state.entries.indices {
                let info = state.entries[idx].info
                if info.tags.contains(normalized) {
                    let filtered = info.tags.filter { $0 != normalized }
                    _ = Self.applyTagsLocked(filtered, to: info.id, in: &state)
                    modifiedIds.insert(info.id)
                }
            }

            for (presetId, storedTags) in state.store.tagsByPresetId {
                let normalizedStored = PresetScanner.normalizeTags(storedTags)
                if normalizedStored.contains(normalized) {
                    state.store.tagsByPresetId[presetId] = normalizedStored.filter { $0 != normalized }
                    if normalized == Self.favoriteTag {
                        state.store.favoriteIds.remove(presetId)
                    }
                    modifiedIds.insert(presetId)
                }
            }

            if normalized == Self.favoriteTag && !state.store.favoriteIds.isEmpty {
                for favId in state.store.favoriteIds where !modifiedIds.contains(favId) {
                    let existingStored = state.store.tagsByPresetId[favId] ?? []
                    state.store.tagsByPresetId[favId] = PresetScanner.normalizeTags(existingStored).filter { $0 != Self.favoriteTag }
                    modifiedIds.insert(favId)
                }
                state.store.favoriteIds.removeAll()
            }

            return modifiedIds.isEmpty ? nil : modifiedIds.count
        }
        return count ?? 0
    }

    @discardableResult
    public func setFavorite(id: String, isFavorite: Bool) -> PresetInfo? {
        mutateStore { state in
            Self.applyFavoriteLocked(id: id, isFavorite: isFavorite, in: &state)
        }
    }

    @discardableResult
    public func toggleFavorite(id: String) -> PresetInfo? {
        mutateStore { state in
            guard let idx = state.byId[id] else { return nil }
            let nextFav = !state.entries[idx].info.isFavorite
            return Self.applyFavoriteLocked(id: id, isFavorite: nextFav, in: &state)
        }
    }

    @discardableResult
    public func quarantine(pathOrId: String, reason: String) -> PresetInfo? {
        let updated: PresetInfo? = mutateStore { state in
            let candidateURL = URL(fileURLWithPath: pathOrId).standardizedFileURL
            let resolvedId: String?
            if state.byId[pathOrId] != nil {
                resolvedId = pathOrId
            } else if let direct = state.pathToId[candidateURL.path] ?? state.pathToId[candidateURL.resolvingSymlinksInPath().path] {
                resolvedId = direct
            } else {
                // Only fall back to filename match when unambiguous (unique filename match).
                let targetName = (pathOrId as NSString).lastPathComponent
                let matches = state.entries.filter { $0.fileURL.lastPathComponent == targetName }
                resolvedId = (matches.count == 1) ? matches[0].info.id : nil
            }

            guard let id = resolvedId, let idx = state.byId[id] else { return nil }
            state.store.quarantined[id] = reason
            let updated = state.entries[idx].info.updating(isQuarantined: true, quarantineReason: .some(reason))
            state.entries[idx].info = updated
            return updated
        }
        if let updated {
            Self.logger.error("Quarantined preset '\(updated.fileName, privacy: .public)' (\(updated.title, privacy: .public)): \(reason, privacy: .public)")
        } else {
            Self.logger.warning("Could not resolve preset to quarantine for '\(pathOrId, privacy: .public)': \(reason, privacy: .public)")
        }
        return updated
    }

    @discardableResult
    public func unquarantine(id: String) -> PresetInfo? {
        mutateStore { state in
            guard let idx = state.byId[id] else { return nil }
            state.store.quarantined.removeValue(forKey: id)
            let updated = state.entries[idx].info.updating(isQuarantined: false, quarantineReason: .some(nil))
            state.entries[idx].info = updated
            return updated
        }
    }

    // MARK: - Public Static Helpers (Preserved API Surface)

    public static func folder(_ presetFolder: String, matches filterFolder: String) -> Bool {
        PresetScanner.folder(presetFolder, matches: filterFolder)
    }

    public static func stablePresetId(relativePath: String, fileSize: Int) -> String {
        PresetScanner.stablePresetId(relativePath: relativePath, fileSize: fileSize)
    }

    public static func normalizeTag(_ raw: String) -> String? {
        PresetScanner.normalizeTag(raw)
    }

    public static func normalizeTags(_ raw: [String]) -> [String] {
        PresetScanner.normalizeTags(raw)
    }

    public static func parseFileName(_ stem: String) -> (author: String?, title: String, tags: [String]) {
        PresetScanner.parseFileName(stem)
    }

    // MARK: - Locked Helpers

    private static func selectLocked(idOrSlug: String, recordHistory: Bool, in state: inout State) -> (info: PresetInfo, url: URL)? {
        guard let resolvedId = resolvePresetIdLocked(idOrSlug, in: state) else { return nil }
        return selectResolvedLocked(id: resolvedId, recordHistory: recordHistory, in: &state)
    }

    private static func selectResolvedLocked(id: String, recordHistory: Bool, in state: inout State) -> (info: PresetInfo, url: URL)? {
        guard let idx = state.byId[id] else { return nil }
        state.currentPresetId = id
        if recordHistory {
            if state.historyIndex + 1 < state.history.count {
                state.history.removeSubrange((state.historyIndex + 1)...)
            }
            if state.history.last != id {
                state.history.append(id)
            }
            state.historyIndex = state.history.count - 1
        }
        let entry = state.entries[idx]
        return (entry.info, entry.fileURL)
    }

    private static func applyTagsLocked(_ normalized: [String], to presetId: String, in state: inout State) -> PresetInfo? {
        guard let idx = state.byId[presetId] else { return nil }
        let isFavorite = normalized.contains(Self.favoriteTag)
        let wasFavorite = state.entries[idx].info.isFavorite
        state.store.tagsByPresetId[presetId] = normalized
        if isFavorite {
            state.store.favoriteIds.insert(presetId)
        } else {
            state.store.favoriteIds.remove(presetId)
        }
        if wasFavorite != isFavorite {
            state.favoritesCount += isFavorite ? 1 : -1
        }
        let updated = state.entries[idx].info.updating(isFavorite: isFavorite, tags: normalized)
        state.entries[idx].info = updated
        state.entries[idx].searchText = PresetScanner.makeSearchText(for: updated)
        return updated
    }

    private static func applyFavoriteLocked(id: String, isFavorite: Bool, in state: inout State) -> PresetInfo? {
        guard let idx = state.byId[id] else { return nil }
        let current = state.entries[idx].info
        let updatedTags: [String]
        if isFavorite {
            updatedTags = PresetScanner.normalizeTags(current.tags + [Self.favoriteTag])
        } else {
            updatedTags = current.tags.filter { $0 != Self.favoriteTag }
        }
        return applyTagsLocked(updatedTags, to: id, in: &state)
    }

    private static func resolvePresetIdLocked(_ idOrSlug: String, in state: State) -> String? {
        if state.byId[idOrSlug] != nil {
            return idOrSlug
        }
        let trimmed = idOrSlug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let matched = state.slugToId[trimmed.lowercased()] {
            return matched
        }
        if let normalized = AcidScopeSlug.normalize(trimmed) {
            return state.slugToId[normalized]
        }
        return nil
    }

    private static func resolvePlaylistIdLocked(_ idOrSlug: String, in state: State) -> String? {
        if state.store.playlists.contains(where: { $0.id == idOrSlug }) {
            return idOrSlug
        }
        let trimmed = idOrSlug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lowered = trimmed.lowercased()
        if let matched = state.store.playlists.first(where: { $0.slug == lowered })?.id {
            return matched
        }
        if let normalized = AcidScopeSlug.normalize(trimmed) {
            return state.store.playlists.first(where: { $0.slug == normalized })?.id
        }
        return nil
    }

    private static func isPlayableLocked(_ id: String, in state: State) -> Bool {
        guard let idx = state.byId[id] else { return false }
        return !state.entries[idx].info.isQuarantined
    }

    private static func activePlaylistLocked(in state: State, overrideId: String? = nil) -> PresetPlaylist? {
        let scopedId = overrideId ?? state.store.activePlaylistId
        guard let scopedId else { return nil }
        return state.store.playlists.first { $0.id == scopedId }
    }

    private static func playlistPlayableIdsLocked(_ playlist: PresetPlaylist, in state: State) -> [String] {
        var ids: [String] = []
        ids.reserveCapacity(playlist.presetIds.count)
        for id in playlist.presetIds where isPlayableLocked(id, in: state) {
            ids.append(id)
        }
        return ids
    }

    private static func randomPlayableLibraryIdLocked(in state: State, excludingCurrent: Bool) -> String? {
        let count = state.entries.count
        guard count > 0 else { return nil }
        let currentId = excludingCurrent ? state.currentPresetId : nil

        for _ in 0..<32 {
            let idx = Int.random(in: 0..<count)
            let info = state.entries[idx].info
            if !info.isQuarantined && (currentId == nil || info.id != currentId) {
                return info.id
            }
        }

        var fallback: [String] = []
        var currentPlayable: String?
        for entry in state.entries where !entry.info.isQuarantined {
            if let currentId, entry.info.id == currentId {
                currentPlayable = entry.info.id
            } else {
                fallback.append(entry.info.id)
            }
        }
        return fallback.randomElement() ?? currentPlayable
    }

    private static func folderSummariesLocked(
        in state: State,
        countsByPath: [String: Int]
    ) -> [PresetFolderInfo] {
        var allPaths = Set(countsByPath.keys)
        for record in state.userFolderRecords {
            allPaths.insert(record.label)
        }
        let userRootByLabel = Dictionary(
            state.userFolderRecords.map { ($0.label, $0.url) },
            uniquingKeysWith: { first, _ in first }
        )
        return allPaths.sorted(by: PresetScanner.compareFolderPaths).map { path in
            let components = path.split(separator: "/").map(String.init)
            let displayName = components.last ?? path
            let depth = max(0, components.count - 1)
            let rootURL = userRootByLabel[path]
            return PresetFolderInfo(
                path: path,
                displayName: displayName,
                depth: depth,
                presetCount: countsByPath[path] ?? 0,
                isUserRoot: rootURL != nil,
                rootURL: rootURL
            )
        }
    }

    private static func userFolderInfosLocked(
        in state: State,
        countsByPath: [String: Int]
    ) -> [PresetUserFolderInfo] {
        state.userFolderRecords.map { record in
            PresetUserFolderInfo(
                url: record.url,
                label: record.label,
                presetCount: countsByPath[record.label] ?? 0,
                exists: record.exists
            )
        }
    }

    private static func computeTagsLocked(in state: State) -> [TagSummary] {
        var counts: [String: Int] = [:]
        for entry in state.entries {
            for tag in entry.info.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .map { TagSummary(tag: $0.key, count: $0.value) }
            .sorted { $0.tag.localizedCaseInsensitiveCompare($1.tag) == .orderedAscending }
    }

    private static func computePlaylistPlayableCountsLocked(in state: State) -> [String: Int] {
        var result: [String: Int] = [:]
        result.reserveCapacity(state.store.playlists.count)
        for playlist in state.store.playlists {
            var count = 0
            for id in playlist.presetIds where isPlayableLocked(id, in: state) {
                count += 1
            }
            result[playlist.id] = count
        }
        return result
    }

    private static func recursiveFolderCounts(for entries: [Entry]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for entry in entries {
            let parts = entry.info.folder.split(separator: "/")
            var prefix = ""
            for part in parts {
                prefix = prefix.isEmpty ? String(part) : "\(prefix)/\(part)"
                counts[prefix, default: 0] += 1
            }
        }
        return counts
    }
}

private extension PresetInfo {
    func updating(
        slug: String? = nil,
        isFavorite: Bool? = nil,
        isQuarantined: Bool? = nil,
        quarantineReason: String?? = nil,
        tags: [String]? = nil
    ) -> PresetInfo {
        PresetInfo(
            id: self.id,
            slug: slug ?? self.slug,
            title: self.title,
            author: self.author,
            folder: self.folder,
            fileName: self.fileName,
            isFavorite: isFavorite ?? self.isFavorite,
            isQuarantined: isQuarantined ?? self.isQuarantined,
            quarantineReason: quarantineReason ?? self.quarantineReason,
            tags: tags ?? self.tags
        )
    }
}
