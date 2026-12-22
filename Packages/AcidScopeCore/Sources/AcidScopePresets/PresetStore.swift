import AcidScopeProtocol
import Foundation

/// Persisted user preset library state (favorites, play counts, quarantine records, user folders, tags, and playlists).
public struct PresetLibraryStoreData: Codable, Equatable, Sendable {
    public var userFolders: [String]
    public var favoriteIds: Set<String>
    public var playCounts: [String: Int]
    public var quarantined: [String: String]
    public var tagsByPresetId: [String: [String]]
    public var playlists: [PresetPlaylist]
    public var activePlaylistId: String?

    public init(
        userFolders: [String] = [],
        favoriteIds: Set<String> = [],
        playCounts: [String: Int] = [:],
        quarantined: [String: String] = [:],
        tagsByPresetId: [String: [String]] = [:],
        playlists: [PresetPlaylist] = [],
        activePlaylistId: String? = nil
    ) {
        self.userFolders = userFolders
        self.favoriteIds = favoriteIds
        self.playCounts = playCounts
        self.quarantined = quarantined
        self.tagsByPresetId = tagsByPresetId
        self.playlists = playlists
        self.activePlaylistId = activePlaylistId
    }

    private enum CodingKeys: String, CodingKey {
        case userFolders
        case favoriteIds
        case playCounts
        case quarantined
        case tagsByPresetId
        case playlists
        case activePlaylistId
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.userFolders = try container.decodeIfPresent([String].self, forKey: .userFolders) ?? []
        self.favoriteIds = try container.decodeIfPresent(Set<String>.self, forKey: .favoriteIds) ?? []
        self.playCounts = try container.decodeIfPresent([String: Int].self, forKey: .playCounts) ?? [:]
        self.quarantined = try container.decodeIfPresent([String: String].self, forKey: .quarantined) ?? [:]
        self.tagsByPresetId = try container.decodeIfPresent([String: [String]].self, forKey: .tagsByPresetId) ?? [:]
        self.playlists = try container.decodeIfPresent([PresetPlaylist].self, forKey: .playlists) ?? []
        self.activePlaylistId = try container.decodeIfPresent(String.self, forKey: .activePlaylistId)
    }
}

public enum PresetStore: Sendable {
    public static func defaultStoreURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return appSupport
            .appendingPathComponent("AcidScope", isDirectory: true)
            .appendingPathComponent("preset-library.json")
    }

    public static func load(from url: URL) -> PresetLibraryStoreData {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? AcidScopeJSONCodec.makeDecoder().decode(PresetLibraryStoreData.self, from: data) else {
            return PresetLibraryStoreData()
        }
        return decoded
    }

    public static func save(_ storeData: PresetLibraryStoreData, to url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = AcidScopeJSONCodec.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let encoded = try? encoder.encode(storeData) {
            try? encoded.write(to: url, options: .atomic)
        }
    }
}
