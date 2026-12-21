import Foundation

/// Persisted user preset library state (favorites, play counts, quarantine records, user folders).
public struct PresetLibraryStoreData: Codable, Equatable, Sendable {
    public var userFolders: [String]
    public var favoriteIds: Set<String>
    public var playCounts: [String: Int]
    public var quarantined: [String: String]

    public init(
        userFolders: [String] = [],
        favoriteIds: Set<String> = [],
        playCounts: [String: Int] = [:],
        quarantined: [String: String] = [:]
    ) {
        self.userFolders = userFolders
        self.favoriteIds = favoriteIds
        self.playCounts = playCounts
        self.quarantined = quarantined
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
              let decoded = try? JSONDecoder().decode(PresetLibraryStoreData.self, from: data) else {
            return PresetLibraryStoreData()
        }
        return decoded
    }

    public static func save(_ storeData: PresetLibraryStoreData, to url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let encoded = try? encoder.encode(storeData) {
            try? encoded.write(to: url, options: .atomic)
        }
    }
}
