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
        self.audio = audio
        self.video = video
        self.metrics = metrics
    }
}
