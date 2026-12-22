import Foundation

public struct PlaybackState: Codable, Equatable, Sendable {
    public let isPaused: Bool
    public let isPresetLocked: Bool
    public let isShuffled: Bool
    public let presetDurationSec: Double
    public let softCutDurationSec: Double
    public let beatSensitivity: Double
    public let hardCutEnabled: Bool
    public let hardCutSensitivity: Double
    public let hardCutDurationSec: Double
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
        hardCutSensitivity: Double = 2.0,
        hardCutDurationSec: Double = 20.0,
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
        self.hardCutSensitivity = hardCutSensitivity
        self.hardCutDurationSec = hardCutDurationSec
        self.meshWidth = meshWidth
        self.meshHeight = meshHeight
    }

    private enum CodingKeys: String, CodingKey {
        case isPaused
        case isPresetLocked
        case isShuffled
        case presetDurationSec
        case softCutDurationSec
        case beatSensitivity
        case hardCutEnabled
        case hardCutSensitivity
        case hardCutDurationSec
        case meshWidth
        case meshHeight
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.isPaused = try container.decode(Bool.self, forKey: .isPaused)
        self.isPresetLocked = try container.decode(Bool.self, forKey: .isPresetLocked)
        self.isShuffled = try container.decode(Bool.self, forKey: .isShuffled)
        self.presetDurationSec = try container.decode(Double.self, forKey: .presetDurationSec)
        self.softCutDurationSec = try container.decode(Double.self, forKey: .softCutDurationSec)
        self.beatSensitivity = try container.decode(Double.self, forKey: .beatSensitivity)
        self.hardCutEnabled = try container.decode(Bool.self, forKey: .hardCutEnabled)
        self.hardCutSensitivity = try container.decodeIfPresent(Double.self, forKey: .hardCutSensitivity) ?? 2.0
        self.hardCutDurationSec = try container.decodeIfPresent(Double.self, forKey: .hardCutDurationSec) ?? 20.0
        self.meshWidth = try container.decode(Int.self, forKey: .meshWidth)
        self.meshHeight = try container.decode(Int.self, forKey: .meshHeight)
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
    public let hardCutSensitivity: Double?
    public let hardCutDurationSec: Double?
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
        hardCutSensitivity: Double? = nil,
        hardCutDurationSec: Double? = nil,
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
        self.hardCutSensitivity = hardCutSensitivity
        self.hardCutDurationSec = hardCutDurationSec
        self.meshWidth = meshWidth
        self.meshHeight = meshHeight
    }
}
