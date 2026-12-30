import Foundation

public enum LocalDisplayMode: String, Codable, Equatable, Sendable {
    case windowed
    case fullscreen
    case borderlessFullscreen
}

public enum HUDMode: String, Codable, Equatable, Sendable {
    case auto
    case always
    case off
}

public enum NDIPixelFormat: String, Codable, Equatable, Sendable {
    case uyvy
    case bgra
}

public struct DisplayDescriptor: Codable, Equatable, Identifiable, Sendable {
    public var id: String { displayId }
    public let displayId: String
    public let name: String
    public let width: Int
    public let height: Int
    public let scaleFactor: Double
    public let isMain: Bool

    public init(
        displayId: String,
        name: String,
        width: Int,
        height: Int,
        scaleFactor: Double = 2.0,
        isMain: Bool = false
    ) {
        self.displayId = displayId
        self.name = name
        self.width = width
        self.height = height
        self.scaleFactor = scaleFactor
        self.isMain = isMain
    }
}

public struct LocalVideoState: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var mode: LocalDisplayMode
    public var displayId: String?
    public var hudMode: HUDMode
    public var fps: Int

    public func clamped() -> LocalVideoState {
        LocalVideoState(
            enabled: enabled,
            mode: mode,
            displayId: displayId,
            hudMode: hudMode,
            fps: min(max(fps, 15), 240)
        )
    }

    public init(
        enabled: Bool = true,
        mode: LocalDisplayMode = .windowed,
        displayId: String? = nil,
        hudMode: HUDMode = .auto,
        fps: Int = 60
    ) {
        self.enabled = enabled
        self.mode = mode
        self.displayId = displayId
        self.hudMode = hudMode
        self.fps = fps
    }
}

public struct NDIVideoState: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var streamName: String
    public var groups: String?
    public var width: Int
    public var height: Int
    public var fps: Double
    public var pixelFormat: NDIPixelFormat
    public var includeAudio: Bool
    public var hudBurnIn: Bool
    public var pauseWhenNoReceivers: Bool
    public var receiverCount: Int

    /// Returns a copy with even-aligned dimensions (16..7680 × 16..4320), safe FPS (1..120), and non-empty stream name.
    public func clamped() -> NDIVideoState {
        let trimmedName = streamName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroups = groups?.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeFPS = fps.isFinite ? min(max(fps, 1.0), 120.0) : 60.0
        return NDIVideoState(
            enabled: enabled,
            streamName: trimmedName.isEmpty ? "AcidScope" : trimmedName,
            groups: (trimmedGroups?.isEmpty ?? true) ? nil : trimmedGroups,
            width: min(7680, max(16, width & ~1)),
            height: min(4320, max(16, height & ~1)),
            fps: safeFPS,
            pixelFormat: pixelFormat,
            includeAudio: includeAudio,
            hudBurnIn: hudBurnIn,
            pauseWhenNoReceivers: pauseWhenNoReceivers,
            receiverCount: max(0, receiverCount)
        )
    }

    public init(
        enabled: Bool = false,
        streamName: String = "AcidScope",
        groups: String? = nil,
        width: Int = 1920,
        height: Int = 1080,
        fps: Double = 60.0,
        pixelFormat: NDIPixelFormat = .uyvy,
        includeAudio: Bool = false,
        hudBurnIn: Bool = false,
        pauseWhenNoReceivers: Bool = true,
        receiverCount: Int = 0
    ) {
        self.enabled = enabled
        self.streamName = streamName
        self.groups = groups
        self.width = width
        self.height = height
        self.fps = fps
        self.pixelFormat = pixelFormat
        self.includeAudio = includeAudio
        self.hudBurnIn = hudBurnIn
        self.pauseWhenNoReceivers = pauseWhenNoReceivers
        self.receiverCount = receiverCount
    }
}

public struct VideoState: Codable, Equatable, Sendable {
    public let local: LocalVideoState
    public let ndi: NDIVideoState

    public init(local: LocalVideoState = LocalVideoState(), ndi: NDIVideoState = NDIVideoState()) {
        self.local = local
        self.ndi = ndi
    }
}

public struct VisualizerLifecycleRequest: Codable, Equatable, Sendable {
    public let local: Bool?
    public let ndi: Bool?

    public init(local: Bool? = nil, ndi: Bool? = nil) {
        self.local = local
        self.ndi = ndi
    }
}
