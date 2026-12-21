import Foundation

public struct PresetInfo: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let author: String?
    public let folder: String
    public let fileName: String
    public let isFavorite: Bool
    public let isQuarantined: Bool
    public let quarantineReason: String?
    public let playCount: Int
    public let tags: [String]

    public init(
        id: String,
        title: String,
        author: String? = nil,
        folder: String,
        fileName: String,
        isFavorite: Bool = false,
        isQuarantined: Bool = false,
        quarantineReason: String? = nil,
        playCount: Int = 0,
        tags: [String] = []
    ) {
        self.id = id
        self.title = title
        self.author = author
        self.folder = folder
        self.fileName = fileName
        self.isFavorite = isFavorite
        self.isQuarantined = isQuarantined
        self.quarantineReason = quarantineReason
        self.playCount = playCount
        self.tags = tags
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
}

public struct PresetStepRequest: Codable, Equatable, Sendable {
    public let transition: TransitionType?

    public init(transition: TransitionType? = nil) {
        self.transition = transition
    }
}

public struct PresetRandomRequest: Codable, Equatable, Sendable {
    public let favoritesOnly: Bool?
    public let transition: TransitionType?

    public init(favoritesOnly: Bool? = nil, transition: TransitionType? = nil) {
        self.favoritesOnly = favoritesOnly
        self.transition = transition
    }
}

public struct PresetPatchRequest: Codable, Equatable, Sendable {
    public let isFavorite: Bool?
    public let isQuarantined: Bool?

    public init(isFavorite: Bool? = nil, isQuarantined: Bool? = nil) {
        self.isFavorite = isFavorite
        self.isQuarantined = isQuarantined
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
