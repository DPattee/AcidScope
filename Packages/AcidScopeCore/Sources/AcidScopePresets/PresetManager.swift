import AcidScopeProtocol
import CryptoKit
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

/// Manages recursive `.milk` preset indexing, stable SHA-256 IDs, favorites, quarantine,
/// shuffle/history navigation, persistence, and live `FSEvents` folder watching.
public final class PresetManager: @unchecked Sendable {
    public static let favoriteTag = "favorite"
    private static let logger = Logger(subsystem: "com.acidscope.mac", category: "presets")
    private struct Entry {
        var info: PresetInfo
        var fileURL: URL
    }

    private struct UserFolderRecord {
        var url: URL
        var label: String
        var exists: Bool
    }

    private struct State {
        var entries: [Entry] = []
        var byId: [String: Int] = [:]
        var pathToId: [String: String] = [:]
        var slugToId: [String: String] = [:]
        var userFolderRecords: [UserFolderRecord] = []
        var history: [String] = []
        var historyIndex: Int = -1
        var currentPresetId: String?
        var isShuffled: Bool = false
        var activePersistentFolders: [String: URL] = [:]
        var store: PresetLibraryStoreData
    }

    private let bundledFolder: URL?
    private let storeURL: URL
    private let accessProvider: any PresetFolderAccessProvider
    private let stateBox: Mutex<State>
    private var watcher: PresetFileWatcher?

    public var onLibraryChanged: (@Sendable ([PresetInfo]) -> Void)?

    public init(
        bundledFolder: URL?,
        storeURL: URL = PresetStore.defaultStoreURL(),
        accessProvider: (any PresetFolderAccessProvider)? = nil,
        enableFileWatcher: Bool = true
    ) {
        self.bundledFolder = bundledFolder?.standardizedFileURL
        self.storeURL = storeURL
        var loaded = PresetStore.load(from: storeURL)
        PlaylistController.ensureUniqueSlugs(in: &loaded.playlists)
        let initialFolderURLs = Self.deduplicatedFolderURLs(
            loaded.userFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
        )
        self.accessProvider = accessProvider ?? DirectPresetFolderAccessProvider(
            initialFolders: initialFolderURLs
        )
        let fm = FileManager.default
        var usedLabels = Set<String>()
        if let bundledFolder = self.bundledFolder,
           fm.fileExists(atPath: bundledFolder.resolvingSymlinksInPath().path) {
            usedLabels.insert("starter")
        }
        let initialRecords = Self.deduplicatedFolderURLs(self.accessProvider.currentFolders()).map { url in
            UserFolderRecord(
                url: url,
                label: Self.uniqueRootLabel(for: url, usedLowercased: &usedLabels),
                exists: fm.fileExists(atPath: url.resolvingSymlinksInPath().path)
            )
        }
        self.stateBox = Mutex(State(userFolderRecords: initialRecords, store: loaded))

        if enableFileWatcher {
            self.watcher = PresetFileWatcher { [weak self] in
                guard let self else { return }
                _ = self.rescan()
                self.onLibraryChanged?(self.list())
            }
        }
    }

    deinit {
        watcher?.stop()
        let active = stateBox.withLock { state -> [URL] in
            let urls = Array(state.activePersistentFolders.values)
            state.activePersistentFolders.removeAll()
            return urls
        }
        for url in active {
            accessProvider.endPersistentAccess(for: url)
        }
    }

    // MARK: - Discovery & Rescan

    public var userFolders: [URL] {
        accessProvider.currentFolders()
    }

    public var totalCount: Int {
        stateBox.withLock { $0.entries.count }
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
        let storeSnapshot = stateBox.withLock { $0.store }
        let configuredUserFolders = Self.deduplicatedFolderURLs(accessProvider.currentFolders())
        var discovered: [Entry] = []
        var seenIds = Set<String>()
        let fm = FileManager.default

        func scanRoot(label rootLabel: String, url rootURL: URL) {
            let resolvedRoot = rootURL.standardizedFileURL.resolvingSymlinksInPath()
            guard let enumerator = fm.enumerator(
                at: resolvedRoot,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            let canonicalRootPrefix = resolvedRoot.path.hasSuffix("/")
                ? resolvedRoot.path
                : resolvedRoot.path + "/"

            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension.lowercased() == "milk" else { continue }
                let standardizedFile = fileURL.standardizedFileURL
                let targetURL = standardizedFile.resolvingSymlinksInPath()
                guard let values = try? targetURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }

                let relativePath: String
                if standardizedFile.path.hasPrefix(canonicalRootPrefix) {
                    relativePath = String(standardizedFile.path.dropFirst(canonicalRootPrefix.count))
                } else if targetURL.path.hasPrefix(canonicalRootPrefix) {
                    relativePath = String(targetURL.path.dropFirst(canonicalRootPrefix.count))
                } else {
                    relativePath = standardizedFile.lastPathComponent
                }
                let fileSize = values.fileSize ?? 0
                let id = Self.stablePresetId(relativePath: "\(rootLabel)/\(relativePath)", fileSize: fileSize)
                guard seenIds.insert(id).inserted else { continue }

                let parsed = Self.parseFileName(standardizedFile.deletingPathExtension().lastPathComponent)
                let relDir = (relativePath as NSString).deletingLastPathComponent
                let folderName = relDir.isEmpty ? rootLabel : "\(rootLabel)/\(relDir)"
                let quarantineReason = storeSnapshot.quarantined[id]
                var tags = storeSnapshot.tagsByPresetId[id].map(Self.normalizeTags) ?? parsed.tags
                let isFavorite = storeSnapshot.favoriteIds.contains(id) || tags.contains(Self.favoriteTag)
                if isFavorite && !tags.contains(Self.favoriteTag) {
                    tags = Self.normalizeTags(tags + [Self.favoriteTag])
                }

                let info = PresetInfo(
                    id: id,
                    title: parsed.title,
                    author: parsed.author,
                    folder: folderName,
                    fileName: standardizedFile.lastPathComponent,
                    isFavorite: isFavorite,
                    isQuarantined: quarantineReason != nil,
                    quarantineReason: quarantineReason,
                    tags: tags
                )
                discovered.append(Entry(info: info, fileURL: targetURL))
            }
        }

        var usedLabels = Set<String>()
        if let bundledFolder, fm.fileExists(atPath: bundledFolder.resolvingSymlinksInPath().path) {
            usedLabels.insert("starter")
            scanRoot(label: "Starter", url: bundledFolder)
        }
        var userFolderRecords: [UserFolderRecord] = []
        for folderURL in configuredUserFolders {
            let label = Self.uniqueRootLabel(for: folderURL, usedLowercased: &usedLabels)
            var exists = false
            try? accessProvider.withAccessSync(to: folderURL) { accessibleURL in
                let standardized = accessibleURL.standardizedFileURL
                let resolved = standardized.resolvingSymlinksInPath()
                exists = fm.fileExists(atPath: standardized.path) || fm.fileExists(atPath: resolved.path)
                if exists {
                    scanRoot(label: label, url: resolved)
                }
            }
            userFolderRecords.append(UserFolderRecord(url: folderURL, label: label, exists: exists))
        }

        discovered.sort { lhs, rhs in
            if lhs.info.folder != rhs.info.folder {
                return Self.compareFolderPaths(lhs.info.folder, rhs.info.folder)
            }
            let titleOrder = lhs.info.title.localizedCaseInsensitiveCompare(rhs.info.title)
            if titleOrder != .orderedSame {
                return titleOrder == .orderedAscending
            }
            return lhs.info.id < rhs.info.id
        }

        var byId: [String: Int] = [:]
        var pathToId: [String: String] = [:]
        var slugToId: [String: String] = [:]
        var usedSlugs = Set<String>()
        for idx in discovered.indices {
            let entry = discovered[idx]
            let baseSlug = AcidScopeSlug.make(from: entry.info.title, fallback: "preset-\(entry.info.id.prefix(8))")
            let uniqueSlug = AcidScopeSlug.unique(base: baseSlug, existing: usedSlugs)
            usedSlugs.insert(uniqueSlug)
            if uniqueSlug != entry.info.slug {
                discovered[idx].info = entry.info.updating(slug: uniqueSlug)
            }
            byId[discovered[idx].info.id] = idx
            pathToId[discovered[idx].fileURL.path] = discovered[idx].info.id
            slugToId[uniqueSlug] = discovered[idx].info.id
        }

        let addedCount = stateBox.withLock { state -> Int in
            let previousIds = Set(state.byId.keys)
            state.entries = discovered
            state.byId = byId
            state.pathToId = pathToId
            state.slugToId = slugToId
            state.userFolderRecords = userFolderRecords
            if let current = state.currentPresetId, byId[current] == nil {
                state.currentPresetId = discovered.first { !$0.info.isQuarantined }?.info.id
            }
            return discovered.filter { !previousIds.contains($0.info.id) }.count
        }

        updateWatchedDirectories(for: configuredUserFolders)
        return PresetRescanResponse(totalCount: discovered.count, addedCount: addedCount)
    }

    private func updateWatchedDirectories(for folders: [URL]) {
        guard let watcher else { return }
        let desired = Dictionary(
            folders.map { ($0.standardizedFileURL.path, Self.normalizedFolderURL($0)) },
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
        let normalized = Self.normalizedFolderURL(url)
        try await accessProvider.addFolder(normalized)
        let snapshot = stateBox.withLock { state -> PresetLibraryStoreData in
            if !state.store.userFolders.contains(where: { Self.normalizedFolderPath($0) == normalized.path }) {
                state.store.userFolders.append(normalized.path)
            }
            return state.store
        }
        PresetStore.save(snapshot, to: storeURL)
        let result = rescan()
        onLibraryChanged?(list())
        return result
    }

    public func removeUserFolder(_ url: URL) async throws -> PresetRescanResponse {
        let normalized = Self.normalizedFolderURL(url)
        try await accessProvider.removeFolder(normalized)
        let snapshot = stateBox.withLock { state -> PresetLibraryStoreData in
            state.store.userFolders.removeAll { Self.normalizedFolderPath($0) == normalized.path }
            return state.store
        }
        PresetStore.save(snapshot, to: storeURL)
        let result = rescan()
        onLibraryChanged?(list())
        return result
    }

    // MARK: - Queries

    public func folderSummaries() -> [PresetFolderInfo] {
        stateBox.withLock { state in
            let countsByPath = Self.recursiveFolderCounts(for: state.entries)
            var allPaths = Set(countsByPath.keys)
            for record in state.userFolderRecords {
                allPaths.insert(record.label)
            }
            let userRootByLabel = Dictionary(
                state.userFolderRecords.map { ($0.label, $0.url) },
                uniquingKeysWith: { first, _ in first }
            )
            return allPaths.sorted(by: Self.compareFolderPaths).map { path in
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
    }

    public func folders() -> [String] {
        folderSummaries().map(\.path)
    }

    public func userFolderInfos() -> [PresetUserFolderInfo] {
        stateBox.withLock { state in
            let countsByPath = Self.recursiveFolderCounts(for: state.entries)
            return state.userFolderRecords.map { record in
                PresetUserFolderInfo(
                    url: record.url,
                    label: record.label,
                    presetCount: countsByPath[record.label] ?? 0,
                    exists: record.exists
                )
            }
        }
    }

    public func allTags() -> [TagSummary] {
        stateBox.withLock { state in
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
    }

    public func list(
        query: String? = nil,
        folder: String? = nil,
        favoritesOnly: Bool = false,
        tag: String? = nil,
        tags: Set<String> = [],
        playlistId: String? = nil
    ) -> [PresetInfo] {
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        var requiredTags = Set(tags.compactMap(Self.normalizeTag))
        if let singleTag = tag.flatMap(Self.normalizeTag) {
            requiredTags.insert(singleTag)
        }

        return stateBox.withLock { state in
            let baseItems: [PresetInfo]
            if let playlistId, !playlistId.isEmpty {
                guard let resolvedId = Self.resolvePlaylistIdLocked(playlistId, in: state),
                      let playlist = state.store.playlists.first(where: { $0.id == resolvedId }) else {
                    return []
                }
                baseItems = playlist.presetIds.compactMap { id -> PresetInfo? in
                    guard let idx = state.byId[id] else { return nil }
                    return state.entries[idx].info
                }
            } else {
                baseItems = state.entries.map(\.info)
            }

            return baseItems.filter { info in
                if favoritesOnly && !info.isFavorite { return false }
                if let folder, !folder.isEmpty, !Self.folder(info.folder, matches: folder) { return false }
                if !requiredTags.isEmpty {
                    let infoTags = Set(info.tags)
                    if !requiredTags.isSubset(of: infoTags) { return false }
                }
                if !trimmedQuery.isEmpty {
                    let haystack = "\(info.title) \(info.slug) \(info.author ?? "") \(info.fileName) \(info.folder) \(info.tags.joined(separator: " "))".lowercased()
                    if !haystack.contains(trimmedQuery) { return false }
                }
                return true
            }
        }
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

    public func resolvePresetId(_ idOrSlug: String) -> String? {
        stateBox.withLock { state in
            Self.resolvePresetIdLocked(idOrSlug, in: state)
        }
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
        stateBox.withLock { state in
            Self.resolvePlaylistIdLocked(idOrSlug, in: state)
        }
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
        let result = stateBox.withLock { state -> (PresetPlaylist, PresetLibraryStoreData)? in
            guard let created = PlaylistController.create(name: name, presetIds: presetIds, in: &state.store.playlists) else {
                return nil
            }
            return (created, state.store)
        }
        guard let result else { return nil }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    @discardableResult
    public func renamePlaylist(id: String, name: String) -> PresetPlaylist? {
        let result = stateBox.withLock { state -> (PresetPlaylist, PresetLibraryStoreData)? in
            guard let updated = PlaylistController.rename(id: id, name: name, in: &state.store.playlists) else {
                return nil
            }
            return (updated, state.store)
        }
        guard let result else { return nil }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    @discardableResult
    public func duplicatePlaylist(id: String, newName: String? = nil) -> PresetPlaylist? {
        let result = stateBox.withLock { state -> (PresetPlaylist, PresetLibraryStoreData)? in
            guard let copy = PlaylistController.duplicate(id: id, newName: newName, in: &state.store.playlists) else {
                return nil
            }
            return (copy, state.store)
        }
        guard let result else { return nil }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    @discardableResult
    public func deletePlaylist(id: String) -> Bool {
        let snapshot = stateBox.withLock { state -> PresetLibraryStoreData? in
            guard PlaylistController.delete(id: id, in: &state.store.playlists, activePlaylistId: &state.store.activePlaylistId) else {
                return nil
            }
            return state.store
        }
        guard let snapshot else { return false }
        PresetStore.save(snapshot, to: storeURL)
        return true
    }

    @discardableResult
    public func setPlaylistPresets(playlistId: String, presetIds: [String]) -> PresetPlaylist? {
        let result = stateBox.withLock { state -> (PresetPlaylist, PresetLibraryStoreData)? in
            guard let updated = PlaylistController.setPresets(playlistId: playlistId, presetIds: presetIds, in: &state.store.playlists) else {
                return nil
            }
            return (updated, state.store)
        }
        guard let result else { return nil }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    @discardableResult
    public func addPresets(_ presetIds: [String], toPlaylist playlistId: String) -> PresetPlaylist? {
        let result = stateBox.withLock { state -> (PresetPlaylist, PresetLibraryStoreData)? in
            guard let updated = PlaylistController.addPresets(presetIds, to: playlistId, in: &state.store.playlists) else {
                return nil
            }
            return (updated, state.store)
        }
        guard let result else { return nil }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    @discardableResult
    public func removePresets(_ presetIds: [String], fromPlaylist playlistId: String) -> PresetPlaylist? {
        let result = stateBox.withLock { state -> (PresetPlaylist, PresetLibraryStoreData)? in
            guard let updated = PlaylistController.removePresets(Set(presetIds), from: playlistId, in: &state.store.playlists) else {
                return nil
            }
            return (updated, state.store)
        }
        guard let result else { return nil }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    @discardableResult
    public func movePresets(inPlaylist playlistId: String, fromOffsets: IndexSet, toOffset: Int) -> PresetPlaylist? {
        let result = stateBox.withLock { state -> (PresetPlaylist, PresetLibraryStoreData)? in
            guard let updated = PlaylistController.movePresets(in: playlistId, fromOffsets: fromOffsets, toOffset: toOffset, in: &state.store.playlists) else {
                return nil
            }
            return (updated, state.store)
        }
        guard let result else { return nil }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    @discardableResult
    public func moveVisiblePresets(
        inPlaylist playlistId: String,
        visiblePresetIds: [String],
        fromOffsets: IndexSet,
        toOffset: Int
    ) -> PresetPlaylist? {
        let result = stateBox.withLock { state -> (PresetPlaylist, PresetLibraryStoreData)? in
            guard let updated = PlaylistController.moveVisiblePresets(
                in: playlistId,
                visiblePresetIds: visiblePresetIds,
                fromOffsets: fromOffsets,
                toOffset: toOffset,
                in: &state.store.playlists
            ) else {
                return nil
            }
            return (updated, state.store)
        }
        guard let result else { return nil }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    @discardableResult
    public func movePlaylists(fromOffsets: IndexSet, toOffset: Int) -> Bool {
        let snapshot = stateBox.withLock { state -> PresetLibraryStoreData? in
            guard PlaylistController.movePlaylists(
                fromOffsets: fromOffsets,
                toOffset: toOffset,
                in: &state.store.playlists
            ) else {
                return nil
            }
            return state.store
        }
        guard let snapshot else { return false }
        PresetStore.save(snapshot, to: storeURL)
        return true
    }

    @discardableResult
    public func setActivePlaylist(id: String?) -> Bool {
        let snapshot = stateBox.withLock { state -> PresetLibraryStoreData? in
            if let id {
                guard let resolvedId = Self.resolvePlaylistIdLocked(id, in: state) else {
                    return nil
                }
                state.store.activePlaylistId = resolvedId
            } else {
                state.store.activePlaylistId = nil
            }
            return state.store
        }
        guard let snapshot else { return false }
        PresetStore.save(snapshot, to: storeURL)
        return true
    }

    // MARK: - Navigation & Selection

    private static func playablePresetIds(in state: State, playlistId: String? = nil) -> [String] {
        let validIds = Set(state.entries.lazy.filter { !$0.info.isQuarantined }.map(\.info.id))
        let scopedId = playlistId ?? state.store.activePlaylistId
        if let scopedId, state.store.playlists.contains(where: { $0.id == scopedId }) {
            return PlaylistController.orderedPlayablePresetIds(
                for: scopedId,
                playlists: state.store.playlists,
                validIds: validIds
            )
        }
        return state.entries.filter { !$0.info.isQuarantined }.map(\.info.id)
    }

    @discardableResult
    public func select(id: String, recordHistory: Bool = true) -> (info: PresetInfo, url: URL)? {
        stateBox.withLock { state -> (PresetInfo, URL)? in
            guard let resolvedId = Self.resolvePresetIdLocked(id, in: state),
                  let idx = state.byId[resolvedId] else { return nil }
            state.currentPresetId = resolvedId
            if recordHistory {
                if state.historyIndex + 1 < state.history.count {
                    state.history.removeSubrange((state.historyIndex + 1)...)
                }
                if state.history.last != resolvedId {
                    state.history.append(resolvedId)
                }
                state.historyIndex = state.history.count - 1
            }
            let entry = state.entries[idx]
            return (entry.info, entry.fileURL)
        }
    }

    @discardableResult
    public func next() -> (info: PresetInfo, url: URL)? {
        let target = stateBox.withLock { state -> (String, Bool)? in
            let playableIds = Self.playablePresetIds(in: state)
            guard !playableIds.isEmpty else { return nil }
            let playableSet = Set(playableIds)

            if state.historyIndex + 1 < state.history.count {
                var idx = state.historyIndex + 1
                while idx < state.history.count {
                    let nextHistId = state.history[idx]
                    if playableSet.contains(nextHistId) {
                        state.historyIndex = idx
                        return (nextHistId, false)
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
            return (chosen, true)
        }
        guard let target else { return nil }
        return select(id: target.0, recordHistory: target.1)
    }

    @discardableResult
    public func previous() -> (info: PresetInfo, url: URL)? {
        let targetId = stateBox.withLock { state -> (String, Bool)? in
            let playableIds = Self.playablePresetIds(in: state)
            guard !playableIds.isEmpty else { return nil }
            let playableSet = Set(playableIds)

            var idx = state.historyIndex - 1
            while idx >= 0 {
                let candidateId = state.history[idx]
                if playableSet.contains(candidateId) {
                    state.historyIndex = idx
                    return (candidateId, false)
                }
                idx -= 1
            }
            guard let chosen = PlaylistController.previousPresetId(
                currentId: state.currentPresetId,
                playableIds: playableIds
            ) else {
                return nil
            }
            return (chosen, true)
        }
        guard let targetId else { return nil }
        return select(id: targetId.0, recordHistory: targetId.1)
    }

    @discardableResult
    public func random(favoritesOnly: Bool = false, playlistId: String? = nil, tag: String? = nil) -> (info: PresetInfo, url: URL)? {
        let normalizedTag = tag.flatMap(Self.normalizeTag)
        let targetId = stateBox.withLock { state -> String? in
            let playableIds = Self.playablePresetIds(in: state, playlistId: playlistId)
            let candidates = playableIds.compactMap { id -> PresetInfo? in
                guard let idx = state.byId[id] else { return nil }
                let info = state.entries[idx].info
                if favoritesOnly && !info.isFavorite { return nil }
                if let normalizedTag, !info.tags.contains(normalizedTag) { return nil }
                return info
            }
            guard !candidates.isEmpty else { return nil }
            if candidates.count > 1, let cur = state.currentPresetId {
                return candidates.filter { $0.id != cur }.randomElement()?.id
            }
            return candidates.randomElement()?.id
        }
        guard let targetId else { return nil }
        return select(id: targetId, recordHistory: true)
    }

    // MARK: - Tags

    @discardableResult
    public func setTags(_ tags: [String], for presetId: String) -> PresetInfo? {
        let normalized = Self.normalizeTags(tags)
        let isFavorite = normalized.contains(Self.favoriteTag)
        let result = stateBox.withLock { state -> (PresetInfo, PresetLibraryStoreData)? in
            guard let idx = state.byId[presetId] else { return nil }
            state.store.tagsByPresetId[presetId] = normalized
            if isFavorite {
                state.store.favoriteIds.insert(presetId)
            } else {
                state.store.favoriteIds.remove(presetId)
            }
            let updated = state.entries[idx].info.updating(isFavorite: isFavorite, tags: normalized)
            state.entries[idx].info = updated
            return (updated, state.store)
        }
        guard let result else { return nil }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    @discardableResult
    public func addTag(_ tag: String, to presetId: String) -> PresetInfo? {
        guard let normalized = Self.normalizeTag(tag) else { return nil }
        let existing = stateBox.withLock { state -> [String]? in
            guard let idx = state.byId[presetId] else { return nil }
            return state.entries[idx].info.tags
        }
        guard let existing else { return nil }
        return setTags(existing + [normalized], for: presetId)
    }

    @discardableResult
    public func removeTag(_ tag: String, from presetId: String) -> PresetInfo? {
        guard let normalized = Self.normalizeTag(tag) else { return nil }
        let existing = stateBox.withLock { state -> [String]? in
            guard let idx = state.byId[presetId] else { return nil }
            return state.entries[idx].info.tags
        }
        guard let existing else { return nil }
        return setTags(existing.filter { $0 != normalized }, for: presetId)
    }

    @discardableResult
    public func renameTag(from oldTag: String, to newTag: String) -> Int {
        guard let oldNormalized = Self.normalizeTag(oldTag),
              let newNormalized = Self.normalizeTag(newTag),
              oldNormalized != newNormalized else {
            return 0
        }
        let result = stateBox.withLock { state -> (Int, PresetLibraryStoreData)? in
            var modifiedIds = Set<String>()

            for idx in state.entries.indices {
                let info = state.entries[idx].info
                if info.tags.contains(oldNormalized) {
                    let mapped = Self.normalizeTags(info.tags.map { $0 == oldNormalized ? newNormalized : $0 })
                    let isFavorite = mapped.contains(Self.favoriteTag)
                    if isFavorite {
                        state.store.favoriteIds.insert(info.id)
                    } else {
                        state.store.favoriteIds.remove(info.id)
                    }
                    state.entries[idx].info = info.updating(isFavorite: isFavorite, tags: mapped)
                    state.store.tagsByPresetId[info.id] = mapped
                    modifiedIds.insert(info.id)
                }
            }

            for (presetId, storedTags) in state.store.tagsByPresetId {
                let normalizedStored = Self.normalizeTags(storedTags)
                if normalizedStored.contains(oldNormalized) {
                    let mapped = Self.normalizeTags(normalizedStored.map { $0 == oldNormalized ? newNormalized : $0 })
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
                    let mapped = Self.normalizeTags(existingStored + [newNormalized])
                    state.store.tagsByPresetId[favId] = mapped
                    modifiedIds.insert(favId)
                }
                state.store.favoriteIds.removeAll()
            }

            guard !modifiedIds.isEmpty else { return nil }
            return (modifiedIds.count, state.store)
        }
        guard let result else { return 0 }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    @discardableResult
    public func deleteTag(_ tag: String) -> Int {
        guard let normalized = Self.normalizeTag(tag) else { return 0 }
        let result = stateBox.withLock { state -> (Int, PresetLibraryStoreData)? in
            var modifiedIds = Set<String>()

            for idx in state.entries.indices {
                let info = state.entries[idx].info
                if info.tags.contains(normalized) {
                    let filtered = info.tags.filter { $0 != normalized }
                    let isFavorite = filtered.contains(Self.favoriteTag)
                    if !isFavorite {
                        state.store.favoriteIds.remove(info.id)
                    }
                    state.entries[idx].info = info.updating(isFavorite: isFavorite, tags: filtered)
                    state.store.tagsByPresetId[info.id] = filtered
                    modifiedIds.insert(info.id)
                }
            }

            for (presetId, storedTags) in state.store.tagsByPresetId {
                let normalizedStored = Self.normalizeTags(storedTags)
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
                    state.store.tagsByPresetId[favId] = Self.normalizeTags(existingStored).filter { $0 != Self.favoriteTag }
                    modifiedIds.insert(favId)
                }
                state.store.favoriteIds.removeAll()
            }

            guard !modifiedIds.isEmpty else { return nil }
            return (modifiedIds.count, state.store)
        }
        guard let result else { return 0 }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    // MARK: - Favorites & Quarantine

    @discardableResult
    public func setFavorite(id: String, isFavorite: Bool) -> PresetInfo? {
        let result = stateBox.withLock { state -> (PresetInfo, PresetLibraryStoreData)? in
            guard let idx = state.byId[id] else { return nil }
            let current = state.entries[idx].info
            let updatedTags: [String]
            if isFavorite {
                state.store.favoriteIds.insert(id)
                updatedTags = Self.normalizeTags(current.tags + [Self.favoriteTag])
            } else {
                state.store.favoriteIds.remove(id)
                updatedTags = current.tags.filter { $0 != Self.favoriteTag }
            }
            state.store.tagsByPresetId[id] = updatedTags
            let updated = current.updating(isFavorite: isFavorite, tags: updatedTags)
            state.entries[idx].info = updated
            return (updated, state.store)
        }
        guard let result else { return nil }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    @discardableResult
    public func toggleFavorite(id: String) -> PresetInfo? {
        let current = stateBox.withLock { state -> Bool? in
            guard let idx = state.byId[id] else { return nil }
            return state.entries[idx].info.isFavorite
        }
        guard let current else { return nil }
        return setFavorite(id: id, isFavorite: !current)
    }

    @discardableResult
    public func quarantine(pathOrId: String, reason: String) -> PresetInfo? {
        let result = stateBox.withLock { state -> (PresetInfo, PresetLibraryStoreData)? in
            let candidateURL = URL(fileURLWithPath: pathOrId).standardizedFileURL
            let resolvedId = state.byId[pathOrId] != nil
                ? pathOrId
                : (state.pathToId[candidateURL.path]
                   ?? state.pathToId[candidateURL.resolvingSymlinksInPath().path]
                   ?? state.entries.first { $0.fileURL.lastPathComponent == (pathOrId as NSString).lastPathComponent }?.info.id)
            guard let id = resolvedId, let idx = state.byId[id] else { return nil }
            state.store.quarantined[id] = reason
            let updated = state.entries[idx].info.updating(isQuarantined: true, quarantineReason: .some(reason))
            state.entries[idx].info = updated
            return (updated, state.store)
        }
        guard let result else {
            Self.logger.warning("Could not resolve preset to quarantine for '\(pathOrId, privacy: .public)': \(reason, privacy: .public)")
            return nil
        }
        Self.logger.error("Quarantined preset '\(result.0.fileName, privacy: .public)' (\(result.0.title, privacy: .public)): \(reason, privacy: .public)")
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    @discardableResult
    public func unquarantine(id: String) -> PresetInfo? {
        let result = stateBox.withLock { state -> (PresetInfo, PresetLibraryStoreData)? in
            guard let idx = state.byId[id] else { return nil }
            state.store.quarantined.removeValue(forKey: id)
            let updated = state.entries[idx].info.updating(isQuarantined: false, quarantineReason: .some(nil))
            state.entries[idx].info = updated
            return (updated, state.store)
        }
        guard let result else { return nil }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    // MARK: - Helpers

    public static func folder(_ presetFolder: String, matches filterFolder: String) -> Bool {
        presetFolder == filterFolder || presetFolder.hasPrefix(filterFolder + "/")
    }

    private static func normalizedFolderURL(_ url: URL) -> URL {
        URL(fileURLWithPath: url.standardizedFileURL.path, isDirectory: true)
    }

    private static func normalizedFolderPath(_ rawPath: String) -> String {
        URL(fileURLWithPath: rawPath, isDirectory: true).standardizedFileURL.path
    }

    private static func deduplicatedFolderURLs(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls {
            let normalized = normalizedFolderURL(url)
            if seen.insert(normalized.path).inserted {
                result.append(normalized)
            }
        }
        return result
    }

    private static func uniqueRootLabel(for folderURL: URL, usedLowercased: inout Set<String>) -> String {
        let standardized = folderURL.standardizedFileURL
        let rawBase = standardized.lastPathComponent
        let baseName = (rawBase.isEmpty || rawBase == "/") ? "Folder" : rawBase
        if usedLowercased.insert(baseName.lowercased()).inserted {
            return baseName
        }

        let parentName = standardized.deletingLastPathComponent().lastPathComponent
        if !parentName.isEmpty && parentName != "/" {
            let parentQualified = "\(baseName) (\(parentName))"
            if usedLowercased.insert(parentQualified.lowercased()).inserted {
                return parentQualified
            }
        }

        var suffix = 2
        while true {
            let candidate = "\(baseName) (\(suffix))"
            if usedLowercased.insert(candidate.lowercased()).inserted {
                return candidate
            }
            suffix += 1
        }
    }

    private static func compareFolderPaths(_ lhs: String, _ rhs: String) -> Bool {
        let leftParts = lhs.split(separator: "/")
        let rightParts = rhs.split(separator: "/")
        let commonCount = min(leftParts.count, rightParts.count)
        for index in 0..<commonCount {
            let order = leftParts[index].localizedCaseInsensitiveCompare(rightParts[index])
            if order != .orderedSame {
                return order == .orderedAscending
            }
        }
        return leftParts.count < rightParts.count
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

    public static func stablePresetId(relativePath: String, fileSize: Int) -> String {
        let input = "\(relativePath)|\(fileSize)"
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    public static func normalizeTag(_ raw: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("#") {
            trimmed.removeFirst()
            trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let collapsed = trimmed
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
        return collapsed.isEmpty ? nil : collapsed
    }

    public static func normalizeTags(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            guard let normalized = normalizeTag(item), seen.insert(normalized).inserted else { continue }
            result.append(normalized)
        }
        return result.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    public static func parseFileName(_ stem: String) -> (author: String?, title: String, tags: [String]) {
        let author: String?
        let title: String
        if let range = stem.range(of: " - ") {
            let parsedAuthor = String(stem[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let parsedTitle = String(stem[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !parsedAuthor.isEmpty && !parsedTitle.isEmpty {
                author = parsedAuthor
                title = parsedTitle
            } else {
                author = nil
                title = stem.trimmingCharacters(in: .whitespaces)
            }
        } else {
            author = nil
            title = stem.trimmingCharacters(in: .whitespaces)
        }
        return (author, title, [])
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
