import Foundation

public struct RenderMetrics: Codable, Equatable, Sendable {
    public let renderFps: Double
    public let gpuFrameMs: Double
    public let ndiReceiverCount: Int
    public let droppedFrames: Int

    public init(renderFps: Double = 0, gpuFrameMs: Double = 0, ndiReceiverCount: Int = 0, droppedFrames: Int = 0) {
        self.renderFps = renderFps
        self.gpuFrameMs = gpuFrameMs
        self.ndiReceiverCount = ndiReceiverCount
        self.droppedFrames = droppedFrames
    }
}

/// Complete canonical state snapshot returned by `GET /api/v1/state` and WS `state.snapshot`.
public struct AppStateSnapshot: Codable, Equatable, Sendable {
    public let serverId: String
    public let serverName: String
    public let updatedAt: Date
    public let playback: PlaybackState
    public let currentPreset: PresetInfo?
    public let historyIndex: Int
    public let presetCount: Int
    public let activePlaylistId: String?
    public let activePlaylistSlug: String?
    public let activePlaylistName: String?
    public let audio: AudioState
    public let video: VideoState
    public let metrics: RenderMetrics

    public init(
        serverId: String,
        serverName: String,
        updatedAt: Date = Date(),
        playback: PlaybackState = PlaybackState(),
        currentPreset: PresetInfo? = nil,
        historyIndex: Int = 0,
        presetCount: Int = 0,
        activePlaylistId: String? = nil,
        activePlaylistSlug: String? = nil,
        activePlaylistName: String? = nil,
        audio: AudioState,
        video: VideoState = VideoState(),
        metrics: RenderMetrics = RenderMetrics()
    ) {
        self.serverId = serverId
        self.serverName = serverName
        self.updatedAt = updatedAt
        self.playback = playback
        self.currentPreset = currentPreset
        self.historyIndex = historyIndex
        self.presetCount = presetCount
        self.activePlaylistId = activePlaylistId
        self.activePlaylistSlug = activePlaylistSlug
        self.activePlaylistName = activePlaylistName
        self.audio = audio
        self.video = video
        self.metrics = metrics
    }

    private enum CodingKeys: String, CodingKey {
        case serverId
        case serverName
        case updatedAt
        case playback
        case currentPreset
        case historyIndex
        case presetCount
        case activePlaylistId
        case activePlaylistSlug
        case activePlaylistName
        case audio
        case video
        case metrics
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.serverId = try container.decode(String.self, forKey: .serverId)
        self.serverName = try container.decode(String.self, forKey: .serverName)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.playback = try container.decode(PlaybackState.self, forKey: .playback)
        self.currentPreset = try container.decodeIfPresent(PresetInfo.self, forKey: .currentPreset)
        self.historyIndex = try container.decode(Int.self, forKey: .historyIndex)
        self.presetCount = try container.decode(Int.self, forKey: .presetCount)
        self.activePlaylistId = try container.decodeIfPresent(String.self, forKey: .activePlaylistId)
        self.activePlaylistSlug = try container.decodeIfPresent(String.self, forKey: .activePlaylistSlug)
        self.activePlaylistName = try container.decodeIfPresent(String.self, forKey: .activePlaylistName)
        self.audio = try container.decode(AudioState.self, forKey: .audio)
        self.video = try container.decode(VideoState.self, forKey: .video)
        self.metrics = try container.decode(RenderMetrics.self, forKey: .metrics)
    }
}
