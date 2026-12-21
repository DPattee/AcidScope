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
    public let enabled: Bool
    public let mode: LocalDisplayMode
    public let displayId: String?
    public let hudMode: HUDMode
    public let fps: Int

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
    public let enabled: Bool
    public let streamName: String
    public let groups: String?
    public let width: Int
    public let height: Int
    public let fps: Double
    public let pixelFormat: NDIPixelFormat
    public let includeAudio: Bool
    public let hudBurnIn: Bool
    public let pauseWhenNoReceivers: Bool
    public let receiverCount: Int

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

public struct LocalVideoPatchRequest: Codable, Equatable, Sendable {
    public let enabled: Bool?
    public let mode: LocalDisplayMode?
    public let displayId: String?
    public let hudMode: HUDMode?
    public let fps: Int?

    public init(
        enabled: Bool? = nil,
        mode: LocalDisplayMode? = nil,
        displayId: String? = nil,
        hudMode: HUDMode? = nil,
        fps: Int? = nil
    ) {
        self.enabled = enabled
        self.mode = mode
        self.displayId = displayId
        self.hudMode = hudMode
        self.fps = fps
    }
}

public struct NDIVideoPatchRequest: Codable, Equatable, Sendable {
    public let enabled: Bool?
    public let streamName: String?
    public let groups: String?
    public let width: Int?
    public let height: Int?
    public let fps: Double?
    public let pixelFormat: NDIPixelFormat?
    public let includeAudio: Bool?
    public let hudBurnIn: Bool?
    public let pauseWhenNoReceivers: Bool?

    public init(
        enabled: Bool? = nil,
        streamName: String? = nil,
        groups: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        fps: Double? = nil,
        pixelFormat: NDIPixelFormat? = nil,
        includeAudio: Bool? = nil,
        hudBurnIn: Bool? = nil,
        pauseWhenNoReceivers: Bool? = nil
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
    }
}
