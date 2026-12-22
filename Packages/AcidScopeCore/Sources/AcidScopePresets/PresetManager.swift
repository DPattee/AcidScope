import AcidScopeProtocol
import CryptoKit
import Foundation
import OSLog
import Synchronization

/// Manages recursive `.milk` preset indexing, stable SHA-256 IDs, favorites, quarantine,
/// shuffle/history navigation, persistence, and live `FSEvents` folder watching.
public final class PresetManager: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.acidscope.mac", category: "presets")
    private struct Entry {
        var info: PresetInfo
        var fileURL: URL
    }

    private struct State {
        var entries: [Entry] = []
        var byId: [String: Int] = [:]
        var pathToId: [String: String] = [:]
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
        let loaded = PresetStore.load(from: storeURL)
        self.accessProvider = accessProvider ?? DirectPresetFolderAccessProvider(
            initialFolders: loaded.userFolders.map { URL(fileURLWithPath: $0, isDirectory: true) }
        )
        self.stateBox = Mutex(State(store: loaded))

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
        let configuredUserFolders = accessProvider.currentFolders()
        var discovered: [Entry] = []
        var seenIds = Set<String>()
        let fm = FileManager.default

        func scanRoot(label rootLabel: String, url rootURL: URL) {
            let standardizedRoot = rootURL.standardizedFileURL
            guard let enumerator = fm.enumerator(
                at: standardizedRoot,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension.lowercased() == "milk" else { continue }
                guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }

                let canonicalRoot = standardizedRoot.path
                let canonicalFile = fileURL.standardizedFileURL.path
                let relativePath: String
                if canonicalFile.hasPrefix(canonicalRoot) {
                    relativePath = String(canonicalFile.dropFirst(canonicalRoot.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                } else {
                    relativePath = fileURL.lastPathComponent
                }
                let fileSize = values.fileSize ?? 0
                let id = Self.stablePresetId(relativePath: "\(rootLabel)/\(relativePath)", fileSize: fileSize)
                guard seenIds.insert(id).inserted else { continue }

                let parsed = Self.parseFileName(fileURL.deletingPathExtension().lastPathComponent)
                let relDir = (relativePath as NSString).deletingLastPathComponent
                let folderName = relDir.isEmpty ? rootLabel : "\(rootLabel)/\(relDir)"
                let quarantineReason = storeSnapshot.quarantined[id]

                let info = PresetInfo(
                    id: id,
                    title: parsed.title,
                    author: parsed.author,
                    folder: folderName,
                    fileName: fileURL.lastPathComponent,
                    isFavorite: storeSnapshot.favoriteIds.contains(id),
                    isQuarantined: quarantineReason != nil,
                    quarantineReason: quarantineReason,
                    playCount: storeSnapshot.playCounts[id] ?? 0,
                    tags: []
                )
                discovered.append(Entry(info: info, fileURL: fileURL.standardizedFileURL))
            }
        }

        if let bundledFolder, fm.fileExists(atPath: bundledFolder.path) {
            scanRoot(label: "Starter", url: bundledFolder)
        }
        for folderURL in configuredUserFolders {
            try? accessProvider.withAccessSync(to: folderURL) { accessibleURL in
                let standardized = accessibleURL.standardizedFileURL
                if fm.fileExists(atPath: standardized.path) {
                    scanRoot(label: standardized.lastPathComponent, url: standardized)
                }
            }
        }

        discovered.sort { lhs, rhs in
            if lhs.info.folder != rhs.info.folder {
                return lhs.info.folder.localizedCaseInsensitiveCompare(rhs.info.folder) == .orderedAscending
            }
            return lhs.info.title.localizedCaseInsensitiveCompare(rhs.info.title) == .orderedAscending
        }

        var byId: [String: Int] = [:]
        var pathToId: [String: String] = [:]
        for (idx, entry) in discovered.enumerated() {
            byId[entry.info.id] = idx
            pathToId[entry.fileURL.path] = entry.info.id
        }

        let addedCount = stateBox.withLock { state -> Int in
            let previousIds = Set(state.byId.keys)
            state.entries = discovered
            state.byId = byId
            state.pathToId = pathToId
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
            uniqueKeysWithValues: folders.map { ($0.standardizedFileURL.path, $0.standardizedFileURL) }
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
        let standardized = url.standardizedFileURL
        try await accessProvider.addFolder(standardized)
        let snapshot = stateBox.withLock { state -> PresetLibraryStoreData in
            if !state.store.userFolders.contains(standardized.path) {
                state.store.userFolders.append(standardized.path)
            }
            return state.store
        }
        PresetStore.save(snapshot, to: storeURL)
        let result = rescan()
        onLibraryChanged?(list())
        return result
    }

    public func removeUserFolder(_ url: URL) async throws -> PresetRescanResponse {
        let standardized = url.standardizedFileURL
        try await accessProvider.removeFolder(standardized)
        let snapshot = stateBox.withLock { state -> PresetLibraryStoreData in
            state.store.userFolders.removeAll { $0 == standardized.path }
            return state.store
        }
        PresetStore.save(snapshot, to: storeURL)
        let result = rescan()
        onLibraryChanged?(list())
        return result
    }

    // MARK: - Queries

    public func folders() -> [String] {
        stateBox.withLock { state in
            Array(Set(state.entries.map(\.info.folder))).sorted {
                $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
            }
        }
    }

    public func list(query: String? = nil, folder: String? = nil, favoritesOnly: Bool = false) -> [PresetInfo] {
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return stateBox.withLock { state in
            state.entries.compactMap { entry -> PresetInfo? in
                let info = entry.info
                if favoritesOnly && !info.isFavorite { return nil }
                if let folder, !folder.isEmpty, info.folder != folder { return nil }
                if !trimmedQuery.isEmpty {
                    let haystack = "\(info.title) \(info.author ?? "") \(info.fileName) \(info.folder)".lowercased()
                    if !haystack.contains(trimmedQuery) { return nil }
                }
                return info
            }
        }
    }

    public func fileURL(for presetId: String) -> URL? {
        stateBox.withLock { state in
            guard let idx = state.byId[presetId] else { return nil }
            return state.entries[idx].fileURL
        }
    }

    // MARK: - Navigation & Selection

    @discardableResult
    public func select(id: String, recordHistory: Bool = true) -> (info: PresetInfo, url: URL)? {
        let result = stateBox.withLock { state -> ((PresetInfo, URL), PresetLibraryStoreData)? in
            guard let idx = state.byId[id] else { return nil }
            state.entries[idx].info = PresetInfo(
                id: state.entries[idx].info.id,
                title: state.entries[idx].info.title,
                author: state.entries[idx].info.author,
                folder: state.entries[idx].info.folder,
                fileName: state.entries[idx].info.fileName,
                isFavorite: state.entries[idx].info.isFavorite,
                isQuarantined: state.entries[idx].info.isQuarantined,
                quarantineReason: state.entries[idx].info.quarantineReason,
                playCount: state.entries[idx].info.playCount + 1,
                tags: state.entries[idx].info.tags
            )
            state.store.playCounts[id] = state.entries[idx].info.playCount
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
            return ((state.entries[idx].info, state.entries[idx].fileURL), state.store)
        }
        guard let result else { return nil }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    @discardableResult
    public func next() -> (info: PresetInfo, url: URL)? {
        let target = stateBox.withLock { state -> (String, Bool)? in
            if state.historyIndex + 1 < state.history.count {
                var idx = state.historyIndex + 1
                while idx < state.history.count {
                    let nextHistId = state.history[idx]
                    if let entryIdx = state.byId[nextHistId], !state.entries[entryIdx].info.isQuarantined {
                        state.historyIndex = idx
                        return (nextHistId, false)
                    }
                    idx += 1
                }
            }
            let validIndices = state.entries.indices.filter { !state.entries[$0].info.isQuarantined }
            guard !validIndices.isEmpty else { return nil }
            if state.isShuffled && validIndices.count > 1 {
                let candidates = validIndices.filter { state.entries[$0].info.id != state.currentPresetId }
                if let chosen = candidates.randomElement() {
                    return (state.entries[chosen].info.id, true)
                }
            }
            if let currentId = state.currentPresetId, let curIdx = state.byId[currentId] {
                if let nextPos = validIndices.first(where: { $0 > curIdx }) {
                    return (state.entries[nextPos].info.id, true)
                }
            }
            return (state.entries[validIndices[0]].info.id, true)
        }
        guard let target else { return nil }
        return select(id: target.0, recordHistory: target.1)
    }

    @discardableResult
    public func previous() -> (info: PresetInfo, url: URL)? {
        let targetId = stateBox.withLock { state -> (String, Bool)? in
            var idx = state.historyIndex - 1
            while idx >= 0 {
                let candidateId = state.history[idx]
                if let entryIdx = state.byId[candidateId], !state.entries[entryIdx].info.isQuarantined {
                    state.historyIndex = idx
                    return (candidateId, false)
                }
                idx -= 1
            }
            let validIndices = state.entries.indices.filter { !state.entries[$0].info.isQuarantined }
            guard !validIndices.isEmpty else { return nil }
            if let currentId = state.currentPresetId, let curIdx = state.byId[currentId] {
                if let prevPos = validIndices.last(where: { $0 < curIdx }) {
                    return (state.entries[prevPos].info.id, true)
                }
            }
            return (state.entries[validIndices.last!].info.id, true)
        }
        guard let targetId else { return nil }
        return select(id: targetId.0, recordHistory: targetId.1)
    }

    @discardableResult
    public func random(favoritesOnly: Bool = false) -> (info: PresetInfo, url: URL)? {
        let targetId = stateBox.withLock { state -> String? in
            let candidates = state.entries.filter { entry in
                !entry.info.isQuarantined && (!favoritesOnly || entry.info.isFavorite)
            }
            guard !candidates.isEmpty else { return nil }
            if candidates.count > 1, let cur = state.currentPresetId {
                return candidates.filter { $0.info.id != cur }.randomElement()?.info.id
            }
            return candidates.randomElement()?.info.id
        }
        guard let targetId else { return nil }
        return select(id: targetId, recordHistory: true)
    }

    // MARK: - Favorites & Quarantine

    @discardableResult
    public func setFavorite(id: String, isFavorite: Bool) -> PresetInfo? {
        let result = stateBox.withLock { state -> (PresetInfo, PresetLibraryStoreData)? in
            guard let idx = state.byId[id] else { return nil }
            if isFavorite {
                state.store.favoriteIds.insert(id)
            } else {
                state.store.favoriteIds.remove(id)
            }
            let old = state.entries[idx].info
            let updated = PresetInfo(
                id: old.id,
                title: old.title,
                author: old.author,
                folder: old.folder,
                fileName: old.fileName,
                isFavorite: isFavorite,
                isQuarantined: old.isQuarantined,
                quarantineReason: old.quarantineReason,
                playCount: old.playCount,
                tags: old.tags
            )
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
            let resolvedId = state.byId[pathOrId] != nil
                ? pathOrId
                : (state.pathToId[URL(fileURLWithPath: pathOrId).standardizedFileURL.path]
                   ?? state.entries.first { $0.fileURL.lastPathComponent == (pathOrId as NSString).lastPathComponent }?.info.id)
            guard let id = resolvedId, let idx = state.byId[id] else { return nil }
            state.store.quarantined[id] = reason
            let old = state.entries[idx].info
            let updated = PresetInfo(
                id: old.id,
                title: old.title,
                author: old.author,
                folder: old.folder,
                fileName: old.fileName,
                isFavorite: old.isFavorite,
                isQuarantined: true,
                quarantineReason: reason,
                playCount: old.playCount,
                tags: old.tags
            )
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
            let old = state.entries[idx].info
            let updated = PresetInfo(
                id: old.id,
                title: old.title,
                author: old.author,
                folder: old.folder,
                fileName: old.fileName,
                isFavorite: old.isFavorite,
                isQuarantined: false,
                quarantineReason: nil,
                playCount: old.playCount,
                tags: old.tags
            )
            state.entries[idx].info = updated
            return (updated, state.store)
        }
        guard let result else { return nil }
        PresetStore.save(result.1, to: storeURL)
        return result.0
    }

    // MARK: - Helpers

    public static func stablePresetId(relativePath: String, fileSize: Int) -> String {
        let input = "\(relativePath)|\(fileSize)"
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    public static func parseFileName(_ stem: String) -> (author: String?, title: String) {
        if let range = stem.range(of: " - ") {
            let author = String(stem[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let title = String(stem[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !author.isEmpty && !title.isEmpty {
                return (author, title)
            }
        }
        return (nil, stem.trimmingCharacters(in: .whitespaces))
    }
}
