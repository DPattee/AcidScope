import Foundation

public struct PresetInfo: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let slug: String
    public let title: String
    public let author: String?
    public let folder: String
    public let fileName: String
    public let isFavorite: Bool
    public let isQuarantined: Bool
    public let quarantineReason: String?
    public let tags: [String]

    public init(
        id: String,
        slug: String? = nil,
        title: String,
        author: String? = nil,
        folder: String,
        fileName: String,
        isFavorite: Bool = false,
        isQuarantined: Bool = false,
        quarantineReason: String? = nil,
        tags: [String] = []
    ) {
        self.id = id
        self.slug = slug.flatMap(AcidScopeSlug.normalize)
            ?? AcidScopeSlug.make(from: title, fallback: "preset-\(id.prefix(8))")
        self.title = title
        self.author = author
        self.folder = folder
        self.fileName = fileName
        self.isFavorite = isFavorite
        self.isQuarantined = isQuarantined
        self.quarantineReason = quarantineReason
        self.tags = tags
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case slug
        case title
        case author
        case folder
        case fileName
        case isFavorite
        case isQuarantined
        case quarantineReason
        case tags
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let title = try container.decode(String.self, forKey: .title)
        let decodedSlug = try container.decodeIfPresent(String.self, forKey: .slug)
        self.id = id
        self.slug = decodedSlug.flatMap(AcidScopeSlug.normalize)
            ?? AcidScopeSlug.make(from: title, fallback: "preset-\(id.prefix(8))")
        self.title = title
        self.author = try container.decodeIfPresent(String.self, forKey: .author)
        self.folder = try container.decode(String.self, forKey: .folder)
        self.fileName = try container.decode(String.self, forKey: .fileName)
        self.isFavorite = try container.decode(Bool.self, forKey: .isFavorite)
        self.isQuarantined = try container.decode(Bool.self, forKey: .isQuarantined)
        self.quarantineReason = try container.decodeIfPresent(String.self, forKey: .quarantineReason)
        self.tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
    }
}

public struct PresetListResponse: Codable, Equatable, Sendable {
    public let items: [PresetInfo]
    public let totalCount: Int
    public let limit: Int
    public let offset: Int

    public init(items: [PresetInfo], totalCount: Int, limit: Int, offset: Int) {
        self.items = items
        self.totalCount = totalCount
        self.limit = limit
        self.offset = offset
    }
}

public struct PresetSelectRequest: Codable, Equatable, Sendable {
    public let presetId: String
    public let transition: TransitionType

    public init(presetId: String, transition: TransitionType = .soft) {
        self.presetId = presetId
        self.transition = transition
    }

    private enum CodingKeys: String, CodingKey {
        case presetId
        case transition
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.presetId = try container.decode(String.self, forKey: .presetId)
        self.transition = try container.decodeIfPresent(TransitionType.self, forKey: .transition) ?? .soft
    }
}

public struct PresetStepRequest: Codable, Equatable, Sendable {
    public let transition: TransitionType?

    public init(transition: TransitionType? = nil) {
        self.transition = transition
    }
}

public struct PresetRandomRequest: Codable, Equatable, Sendable {
    public let favoritesOnly: Bool?
    public let playlistId: String?
    public let tag: String?
    public let transition: TransitionType?

    public init(
        favoritesOnly: Bool? = nil,
        playlistId: String? = nil,
        tag: String? = nil,
        transition: TransitionType? = nil
    ) {
        self.favoritesOnly = favoritesOnly
        self.playlistId = playlistId
        self.tag = tag
        self.transition = transition
    }
}

public struct PresetPatchRequest: Codable, Equatable, Sendable {
    public let isFavorite: Bool?
    public let isQuarantined: Bool?
    public let tags: [String]?

    public init(
        isFavorite: Bool? = nil,
        isQuarantined: Bool? = nil,
        tags: [String]? = nil
    ) {
        self.isFavorite = isFavorite
        self.isQuarantined = isQuarantined
        self.tags = tags
    }
}

public struct PresetRescanResponse: Codable, Equatable, Sendable {
    public let totalCount: Int
    public let addedCount: Int

    public init(totalCount: Int, addedCount: Int) {
        self.totalCount = totalCount
        self.addedCount = addedCount
    }
}

public struct PresetPlaylist: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let slug: String
    public let name: String
    public let presetIds: [String]
    public let createdAt: Date
    public let updatedAt: Date

    public init(
        id: String,
        slug: String? = nil,
        name: String,
        presetIds: [String] = [],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.slug = slug.flatMap(AcidScopeSlug.normalize)
            ?? AcidScopeSlug.make(from: name, fallback: "playlist-\(id.prefix(8))")
        self.name = name
        self.presetIds = presetIds
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case slug
        case name
        case presetIds
        case createdAt
        case updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decode(String.self, forKey: .id)
        let name = try container.decode(String.self, forKey: .name)
        let decodedSlug = try container.decodeIfPresent(String.self, forKey: .slug)
        self.id = id
        self.slug = decodedSlug.flatMap(AcidScopeSlug.normalize)
            ?? AcidScopeSlug.make(from: name, fallback: "playlist-\(id.prefix(8))")
        self.name = name
        self.presetIds = try container.decodeIfPresent([String].self, forKey: .presetIds) ?? []
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}

public struct PlaylistCreateRequest: Codable, Equatable, Sendable {
    public let name: String
    public let presetIds: [String]

    public init(name: String, presetIds: [String] = []) {
        self.name = name
        self.presetIds = presetIds
    }

    private enum CodingKeys: String, CodingKey {
        case name
        case presetIds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = try container.decode(String.self, forKey: .name)
        self.presetIds = try container.decodeIfPresent([String].self, forKey: .presetIds) ?? []
    }
}

public struct PlaylistPatchRequest: Codable, Equatable, Sendable {
    public let name: String?
    public let presetIds: [String]?

    public init(name: String? = nil, presetIds: [String]? = nil) {
        self.name = name
        self.presetIds = presetIds
    }
}

public struct ActivePlaylistSelectRequest: Codable, Equatable, Sendable {
    public let playlistId: String?

    public init(playlistId: String? = nil) {
        self.playlistId = playlistId
    }
}

public struct TagSummary: Codable, Equatable, Identifiable, Sendable {
    public var id: String { tag }
    public let tag: String
    public let count: Int

    public init(tag: String, count: Int) {
        self.tag = tag
        self.count = count
    }
}
