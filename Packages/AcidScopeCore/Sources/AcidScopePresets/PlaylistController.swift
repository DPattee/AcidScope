import AcidScopeProtocol
import Foundation

/// Pure, lock-free playlist operations invoked by `PresetManager` inside its state lock.
public enum PlaylistController: Sendable {
    public static func deduplicatedPresetIds(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(ids.count)
        for id in ids {
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            result.append(id)
        }
        return result
    }

    public static func normalizedPlaylistName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func ensureUniqueSlugs(in playlists: inout [PresetPlaylist]) {
        var used = Set<String>()
        for index in playlists.indices {
            let existing = playlists[index]
            let fallbackBase = AcidScopeSlug.make(from: existing.name, fallback: "playlist-\(existing.id.prefix(8))")
            let candidate = AcidScopeSlug.isValid(existing.slug) ? existing.slug : fallbackBase
            let uniqueSlug = AcidScopeSlug.unique(base: candidate, existing: used)
            used.insert(uniqueSlug)
            if uniqueSlug != existing.slug {
                playlists[index] = PresetPlaylist(
                    id: existing.id,
                    slug: uniqueSlug,
                    name: existing.name,
                    presetIds: existing.presetIds,
                    createdAt: existing.createdAt,
                    updatedAt: existing.updatedAt
                )
            }
        }
    }

    @discardableResult
    public static func create(
        name: String,
        presetIds: [String],
        in playlists: inout [PresetPlaylist],
        now: Date = Date()
    ) -> PresetPlaylist? {
        guard let normalized = normalizedPlaylistName(name) else { return nil }
        let id = UUID().uuidString.lowercased()
        let baseSlug = AcidScopeSlug.make(from: normalized, fallback: "playlist-\(id.prefix(8))")
        let slug = AcidScopeSlug.unique(base: baseSlug, existing: Set(playlists.map(\.slug)))
        let playlist = PresetPlaylist(
            id: id,
            slug: slug,
            name: normalized,
            presetIds: deduplicatedPresetIds(presetIds),
            createdAt: now,
            updatedAt: now
        )
        playlists.append(playlist)
        return playlist
    }

    @discardableResult
    public static func rename(
        id: String,
        name: String,
        in playlists: inout [PresetPlaylist],
        now: Date = Date()
    ) -> PresetPlaylist? {
        guard let normalized = normalizedPlaylistName(name),
              let index = playlists.firstIndex(where: { $0.id == id }) else {
            return nil
        }
        let existing = playlists[index]
        var otherSlugs = Set(playlists.map(\.slug))
        otherSlugs.remove(existing.slug)
        let baseSlug = AcidScopeSlug.make(from: normalized, fallback: "playlist-\(existing.id.prefix(8))")
        let slug = AcidScopeSlug.unique(base: baseSlug, existing: otherSlugs)
        let updated = PresetPlaylist(
            id: existing.id,
            slug: slug,
            name: normalized,
            presetIds: existing.presetIds,
            createdAt: existing.createdAt,
            updatedAt: now
        )
        playlists[index] = updated
        return updated
    }

    @discardableResult
    public static func duplicate(
        id: String,
        newName: String? = nil,
        in playlists: inout [PresetPlaylist],
        now: Date = Date()
    ) -> PresetPlaylist? {
        guard let source = playlists.first(where: { $0.id == id }) else { return nil }
        let candidateName = newName.flatMap(normalizedPlaylistName) ?? "\(source.name) Copy"
        let copyId = UUID().uuidString.lowercased()
        let baseSlug = AcidScopeSlug.make(from: candidateName, fallback: "playlist-\(copyId.prefix(8))")
        let slug = AcidScopeSlug.unique(base: baseSlug, existing: Set(playlists.map(\.slug)))
        let copy = PresetPlaylist(
            id: copyId,
            slug: slug,
            name: candidateName,
            presetIds: source.presetIds,
            createdAt: now,
            updatedAt: now
        )
        playlists.append(copy)
        return copy
    }

    @discardableResult
    public static func delete(
        id: String,
        in playlists: inout [PresetPlaylist],
        activePlaylistId: inout String?
    ) -> Bool {
        guard let index = playlists.firstIndex(where: { $0.id == id }) else { return false }
        playlists.remove(at: index)
        if activePlaylistId == id {
            activePlaylistId = nil
        }
        return true
    }

    @discardableResult
    public static func setPresets(
        playlistId: String,
        presetIds: [String],
        in playlists: inout [PresetPlaylist],
        now: Date = Date()
    ) -> PresetPlaylist? {
        guard let index = playlists.firstIndex(where: { $0.id == playlistId }) else { return nil }
        let existing = playlists[index]
        let updated = PresetPlaylist(
            id: existing.id,
            slug: existing.slug,
            name: existing.name,
            presetIds: deduplicatedPresetIds(presetIds),
            createdAt: existing.createdAt,
            updatedAt: now
        )
        playlists[index] = updated
        return updated
    }

    @discardableResult
    public static func addPresets(
        _ presetIds: [String],
        to playlistId: String,
        in playlists: inout [PresetPlaylist],
        now: Date = Date()
    ) -> PresetPlaylist? {
        guard let index = playlists.firstIndex(where: { $0.id == playlistId }) else { return nil }
        let existing = playlists[index]
        let merged = deduplicatedPresetIds(existing.presetIds + presetIds)
        let updated = PresetPlaylist(
            id: existing.id,
            slug: existing.slug,
            name: existing.name,
            presetIds: merged,
            createdAt: existing.createdAt,
            updatedAt: now
        )
        playlists[index] = updated
        return updated
    }

    @discardableResult
    public static func removePresets(
        _ presetIds: Set<String>,
        from playlistId: String,
        in playlists: inout [PresetPlaylist],
        now: Date = Date()
    ) -> PresetPlaylist? {
        guard let index = playlists.firstIndex(where: { $0.id == playlistId }) else { return nil }
        let existing = playlists[index]
        let filtered = existing.presetIds.filter { !presetIds.contains($0) }
        let updated = PresetPlaylist(
            id: existing.id,
            slug: existing.slug,
            name: existing.name,
            presetIds: filtered,
            createdAt: existing.createdAt,
            updatedAt: now
        )
        playlists[index] = updated
        return updated
    }

    @discardableResult
    public static func movePresets(
        in playlistId: String,
        fromOffsets: IndexSet,
        toOffset: Int,
        in playlists: inout [PresetPlaylist],
        now: Date = Date()
    ) -> PresetPlaylist? {
        guard let index = playlists.firstIndex(where: { $0.id == playlistId }) else { return nil }
        let existing = playlists[index]
        var items = existing.presetIds
        let validOffsets = fromOffsets.filter { $0 >= 0 && $0 < items.count }
        guard !validOffsets.isEmpty else { return existing }

        let moving = validOffsets.map { items[$0] }
        let removedBeforeDestination = validOffsets.filter { $0 < toOffset }.count
        for offset in validOffsets.sorted(by: >) {
            items.remove(at: offset)
        }
        let adjustedDestination = max(0, min(toOffset - removedBeforeDestination, items.count))
        items.insert(contentsOf: moving, at: adjustedDestination)

        let updated = PresetPlaylist(
            id: existing.id,
            slug: existing.slug,
            name: existing.name,
            presetIds: items,
            createdAt: existing.createdAt,
            updatedAt: now
        )
        playlists[index] = updated
        return updated
    }

    @discardableResult
    public static func moveVisiblePresets(
        in playlistId: String,
        visiblePresetIds: [String],
        fromOffsets: IndexSet,
        toOffset: Int,
        in playlists: inout [PresetPlaylist],
        now: Date = Date()
    ) -> PresetPlaylist? {
        guard let index = playlists.firstIndex(where: { $0.id == playlistId }) else { return nil }
        let existing = playlists[index]
        let visibleSet = Set(visiblePresetIds)
        var reordered = existing.presetIds.filter { visibleSet.contains($0) }
        let validOffsets = fromOffsets.filter { $0 >= 0 && $0 < reordered.count }
        guard !validOffsets.isEmpty else { return existing }

        let moving = validOffsets.map { reordered[$0] }
        let removedBeforeDestination = validOffsets.filter { $0 < toOffset }.count
        for offset in validOffsets.sorted(by: >) {
            reordered.remove(at: offset)
        }
        let adjustedDestination = max(0, min(toOffset - removedBeforeDestination, reordered.count))
        reordered.insert(contentsOf: moving, at: adjustedDestination)

        var iterator = reordered.makeIterator()
        let merged = existing.presetIds.map { id in
            visibleSet.contains(id) ? (iterator.next() ?? id) : id
        }

        let updated = PresetPlaylist(
            id: existing.id,
            slug: existing.slug,
            name: existing.name,
            presetIds: merged,
            createdAt: existing.createdAt,
            updatedAt: now
        )
        playlists[index] = updated
        return updated
    }

    @discardableResult
    public static func movePlaylists(
        fromOffsets: IndexSet,
        toOffset: Int,
        in playlists: inout [PresetPlaylist]
    ) -> Bool {
        let validOffsets = fromOffsets.filter { $0 >= 0 && $0 < playlists.count }
        guard !validOffsets.isEmpty else { return false }

        let moving = validOffsets.map { playlists[$0] }
        let removedBeforeDestination = validOffsets.filter { $0 < toOffset }.count
        for offset in validOffsets.sorted(by: >) {
            playlists.remove(at: offset)
        }
        let adjustedDestination = max(0, min(toOffset - removedBeforeDestination, playlists.count))
        playlists.insert(contentsOf: moving, at: adjustedDestination)
        return true
    }

    public static func orderedPlayablePresetIds(
        for playlistId: String,
        playlists: [PresetPlaylist],
        validIds: Set<String>
    ) -> [String] {
        guard let playlist = playlists.first(where: { $0.id == playlistId }) else { return [] }
        return playlist.presetIds.filter { validIds.contains($0) }
    }

    public static func nextPresetId(
        currentId: String?,
        isShuffled: Bool,
        playableIds: [String]
    ) -> String? {
        guard !playableIds.isEmpty else { return nil }
        if isShuffled && playableIds.count > 1 {
            let candidates = playableIds.filter { $0 != currentId }
            if let chosen = candidates.randomElement() {
                return chosen
            }
        }
        if let currentId, let currentIndex = playableIds.firstIndex(of: currentId) {
            return playableIds[(currentIndex + 1) % playableIds.count]
        }
        return playableIds[0]
    }

    public static func previousPresetId(
        currentId: String?,
        playableIds: [String]
    ) -> String? {
        guard !playableIds.isEmpty else { return nil }
        if let currentId, let currentIndex = playableIds.firstIndex(of: currentId) {
            return playableIds[(currentIndex - 1 + playableIds.count) % playableIds.count]
        }
        return playableIds.last
    }
}
