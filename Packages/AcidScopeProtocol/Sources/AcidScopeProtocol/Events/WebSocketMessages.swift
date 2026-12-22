import Foundation

public enum WebSocketChannel: String, Codable, Equatable, Sendable {
    case state
    case audioLevels = "audio.levels"
    case metrics
}

public struct PresetChangedPayload: Codable, Equatable, Sendable {
    public let currentPreset: PresetInfo
    public let historyIndex: Int
    public let transition: TransitionType

    public init(currentPreset: PresetInfo, historyIndex: Int, transition: TransitionType) {
        self.currentPreset = currentPreset
        self.historyIndex = historyIndex
        self.transition = transition
    }
}

/// Discriminated server -> client events over `/api/v1/ws`.
public enum WebSocketEvent: Equatable, Sendable {
    case stateSnapshot(AppStateSnapshot)
    case presetChanged(PresetChangedPayload)
    case playlistsUpdated([PresetPlaylist])
    case playbackUpdated(PlaybackState)
    case audioUpdated(AudioState)
    case audioSourcesChanged(AudioSourcesResponse)
    case audioLevels(AudioLevels)
    case videoUpdated(VideoState)
    case metricsUpdated(RenderMetrics)
    case pong(Int64)
}

extension WebSocketEvent: Codable {
    private enum CodingKeys: String, CodingKey {
        case type
        case payload
        case ts
    }

    private enum EventType: String, Codable {
        case stateSnapshot = "state.snapshot"
        case presetChanged = "preset.changed"
        case playlistsUpdated = "playlists.updated"
        case playbackUpdated = "playback.updated"
        case audioUpdated = "audio.updated"
        case audioSourcesChanged = "audio.sources_changed"
        case audioLevels = "audio.levels"
        case videoUpdated = "video.updated"
        case metricsUpdated = "metrics.updated"
        case pong
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(EventType.self, forKey: .type)
        switch type {
        case .stateSnapshot:
            self = .stateSnapshot(try container.decode(AppStateSnapshot.self, forKey: .payload))
        case .presetChanged:
            self = .presetChanged(try container.decode(PresetChangedPayload.self, forKey: .payload))
        case .playlistsUpdated:
            self = .playlistsUpdated(try container.decode([PresetPlaylist].self, forKey: .payload))
        case .playbackUpdated:
            self = .playbackUpdated(try container.decode(PlaybackState.self, forKey: .payload))
        case .audioUpdated:
            self = .audioUpdated(try container.decode(AudioState.self, forKey: .payload))
        case .audioSourcesChanged:
            self = .audioSourcesChanged(try container.decode(AudioSourcesResponse.self, forKey: .payload))
        case .audioLevels:
            self = .audioLevels(try container.decode(AudioLevels.self, forKey: .payload))
        case .videoUpdated:
            self = .videoUpdated(try container.decode(VideoState.self, forKey: .payload))
        case .metricsUpdated:
            self = .metricsUpdated(try container.decode(RenderMetrics.self, forKey: .payload))
        case .pong:
            self = .pong(try container.decode(Int64.self, forKey: .ts))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .stateSnapshot(let value):
            try container.encode(EventType.stateSnapshot, forKey: .type)
            try container.encode(value, forKey: .payload)
        case .presetChanged(let value):
            try container.encode(EventType.presetChanged, forKey: .type)
            try container.encode(value, forKey: .payload)
        case .playlistsUpdated(let value):
            try container.encode(EventType.playlistsUpdated, forKey: .type)
            try container.encode(value, forKey: .payload)
        case .playbackUpdated(let value):
            try container.encode(EventType.playbackUpdated, forKey: .type)
            try container.encode(value, forKey: .payload)
        case .audioUpdated(let value):
            try container.encode(EventType.audioUpdated, forKey: .type)
            try container.encode(value, forKey: .payload)
        case .audioSourcesChanged(let value):
            try container.encode(EventType.audioSourcesChanged, forKey: .type)
            try container.encode(value, forKey: .payload)
        case .audioLevels(let value):
            try container.encode(EventType.audioLevels, forKey: .type)
            try container.encode(value, forKey: .payload)
        case .videoUpdated(let value):
            try container.encode(EventType.videoUpdated, forKey: .type)
            try container.encode(value, forKey: .payload)
        case .metricsUpdated(let value):
            try container.encode(EventType.metricsUpdated, forKey: .type)
            try container.encode(value, forKey: .payload)
        case .pong(let ts):
            try container.encode(EventType.pong, forKey: .type)
            try container.encode(ts, forKey: .ts)
        }
    }
}

/// Discriminated client -> server commands over `/api/v1/ws`.
public enum WebSocketCommand: Equatable, Sendable {
    case subscribe(channels: [WebSocketChannel])
    case ping(ts: Int64)
}

extension WebSocketCommand: Codable {
    private enum CodingKeys: String, CodingKey {
        case type
        case channels
        case ts
    }

    private enum CommandType: String, Codable {
        case subscribe
        case ping
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(CommandType.self, forKey: .type)
        switch type {
        case .subscribe:
            self = .subscribe(channels: try container.decode([WebSocketChannel].self, forKey: .channels))
        case .ping:
            self = .ping(ts: try container.decode(Int64.self, forKey: .ts))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .subscribe(let channels):
            try container.encode(CommandType.subscribe, forKey: .type)
            try container.encode(channels, forKey: .channels)
        case .ping(let ts):
            try container.encode(CommandType.ping, forKey: .type)
            try container.encode(ts, forKey: .ts)
        }
    }
}
