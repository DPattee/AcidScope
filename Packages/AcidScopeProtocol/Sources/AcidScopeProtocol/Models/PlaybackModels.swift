import Foundation

public struct PlaybackState: Codable, Equatable, Sendable {
    public let isPaused: Bool
    public let isPresetLocked: Bool
    public let isShuffled: Bool
    public let presetDurationSec: Double
    public let softCutDurationSec: Double
    public let beatSensitivity: Double
    public let hardCutEnabled: Bool
    public let meshWidth: Int
    public let meshHeight: Int

    public init(
        isPaused: Bool = false,
        isPresetLocked: Bool = false,
        isShuffled: Bool = false,
        presetDurationSec: Double = 30.0,
        softCutDurationSec: Double = 3.0,
        beatSensitivity: Double = 1.0,
        hardCutEnabled: Bool = false,
        meshWidth: Int = 48,
        meshHeight: Int = 36
    ) {
        self.isPaused = isPaused
        self.isPresetLocked = isPresetLocked
        self.isShuffled = isShuffled
        self.presetDurationSec = presetDurationSec
        self.softCutDurationSec = softCutDurationSec
        self.beatSensitivity = beatSensitivity
        self.hardCutEnabled = hardCutEnabled
        self.meshWidth = meshWidth
        self.meshHeight = meshHeight
    }
}

public struct PlaybackPatchRequest: Codable, Equatable, Sendable {
    public let isPaused: Bool?
    public let isPresetLocked: Bool?
    public let isShuffled: Bool?
    public let presetDurationSec: Double?
    public let softCutDurationSec: Double?
    public let beatSensitivity: Double?
    public let hardCutEnabled: Bool?
    public let meshWidth: Int?
    public let meshHeight: Int?

    public init(
        isPaused: Bool? = nil,
        isPresetLocked: Bool? = nil,
        isShuffled: Bool? = nil,
        presetDurationSec: Double? = nil,
        softCutDurationSec: Double? = nil,
        beatSensitivity: Double? = nil,
        hardCutEnabled: Bool? = nil,
        meshWidth: Int? = nil,
        meshHeight: Int? = nil
    ) {
        self.isPaused = isPaused
        self.isPresetLocked = isPresetLocked
        self.isShuffled = isShuffled
        self.presetDurationSec = presetDurationSec
        self.softCutDurationSec = softCutDurationSec
        self.beatSensitivity = beatSensitivity
        self.hardCutEnabled = hardCutEnabled
        self.meshWidth = meshWidth
        self.meshHeight = meshHeight
    }
}
