import Foundation

public enum AudioSourceType: String, Codable, Equatable, Sendable {
    case systemTap
    case appTap
    case inputDevice
    case ndi
}

public enum AudioPermissionStatus: String, Codable, Equatable, Sendable {
    case unknown
    case granted
    case deniedOrSilent
    case unavailable
}

public enum NDIConnectionState: String, Codable, Equatable, Sendable {
    case disconnected
    case connecting
    case connected
    case reconnecting
}

public struct ActiveAudioSource: Codable, Equatable, Sendable {
    public let type: AudioSourceType
    public let identifier: String?
    public let displayName: String
    public let channelOffset: Int
    public let sampleRate: Double?
    public let channels: Int?
    public let ndiConnectionState: NDIConnectionState?

    public init(
        type: AudioSourceType,
        identifier: String? = nil,
        displayName: String,
        channelOffset: Int = 0,
        sampleRate: Double? = nil,
        channels: Int? = nil,
        ndiConnectionState: NDIConnectionState? = nil
    ) {
        self.type = type
        self.identifier = identifier
        self.displayName = displayName
        self.channelOffset = channelOffset
        self.sampleRate = sampleRate
        self.channels = channels
        self.ndiConnectionState = ndiConnectionState
    }
}

public struct AudioSettings: Codable, Equatable, Sendable {
    public let gainDb: Double
    public let agcEnabled: Bool
    public let isMuted: Bool
    public let bassSensitivity: Double
    public let midSensitivity: Double
    public let trebleSensitivity: Double

    public init(
        gainDb: Double = 0.0,
        agcEnabled: Bool = true,
        isMuted: Bool = false,
        bassSensitivity: Double = 1.0,
        midSensitivity: Double = 1.0,
        trebleSensitivity: Double = 1.0
    ) {
        self.gainDb = gainDb
        self.agcEnabled = agcEnabled
        self.isMuted = isMuted
        self.bassSensitivity = bassSensitivity
        self.midSensitivity = midSensitivity
        self.trebleSensitivity = trebleSensitivity
    }

    private enum CodingKeys: String, CodingKey {
        case gainDb
        case agcEnabled
        case isMuted
        case bassSensitivity
        case midSensitivity
        case trebleSensitivity
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.gainDb = try container.decode(Double.self, forKey: .gainDb)
        self.agcEnabled = try container.decode(Bool.self, forKey: .agcEnabled)
        self.isMuted = try container.decode(Bool.self, forKey: .isMuted)
        self.bassSensitivity = try container.decodeIfPresent(Double.self, forKey: .bassSensitivity) ?? 1.0
        self.midSensitivity = try container.decodeIfPresent(Double.self, forKey: .midSensitivity) ?? 1.0
        self.trebleSensitivity = try container.decodeIfPresent(Double.self, forKey: .trebleSensitivity) ?? 1.0
    }
}

public struct AudioState: Codable, Equatable, Sendable {
    public let activeSource: ActiveAudioSource
    public let settings: AudioSettings
    public let systemTapAvailable: Bool
    public let permissionStatus: AudioPermissionStatus
    public let isSilent: Bool

    public init(
        activeSource: ActiveAudioSource,
        settings: AudioSettings = AudioSettings(),
        systemTapAvailable: Bool = true,
        permissionStatus: AudioPermissionStatus = .unknown,
        isSilent: Bool = false
    ) {
        self.activeSource = activeSource
        self.settings = settings
        self.systemTapAvailable = systemTapAvailable
        self.permissionStatus = permissionStatus
        self.isSilent = isSilent
    }
}

public struct RunningAudioApp: Codable, Equatable, Identifiable, Sendable {
    public var id: String { bundleId ?? String(pid) }
    public let pid: Int32
    public let bundleId: String?
    public let name: String

    public init(pid: Int32, bundleId: String?, name: String) {
        self.pid = pid
        self.bundleId = bundleId
        self.name = name
    }
}

public struct AudioInputDevice: Codable, Equatable, Identifiable, Sendable {
    public var id: String { uid }
    public let uid: String
    public let name: String
    public let channelCount: Int
    public let sampleRate: Double
    public let isDefault: Bool

    public init(uid: String, name: String, channelCount: Int, sampleRate: Double, isDefault: Bool = false) {
        self.uid = uid
        self.name = name
        self.channelCount = channelCount
        self.sampleRate = sampleRate
        self.isDefault = isDefault
    }
}

public struct NDISourceDescriptor: Codable, Equatable, Identifiable, Sendable {
    public var id: String { name }
    public let name: String
    public let urlAddress: String?

    public init(name: String, urlAddress: String? = nil) {
        self.name = name
        self.urlAddress = urlAddress
    }
}

public struct AudioSourcesResponse: Codable, Equatable, Sendable {
    public let systemTapAvailable: Bool
    public let permissionStatus: AudioPermissionStatus
    public let runningApps: [RunningAudioApp]
    public let inputDevices: [AudioInputDevice]
    public let ndiSources: [NDISourceDescriptor]

    public init(
        systemTapAvailable: Bool,
        permissionStatus: AudioPermissionStatus,
        runningApps: [RunningAudioApp],
        inputDevices: [AudioInputDevice],
        ndiSources: [NDISourceDescriptor]
    ) {
        self.systemTapAvailable = systemTapAvailable
        self.permissionStatus = permissionStatus
        self.runningApps = runningApps
        self.inputDevices = inputDevices
        self.ndiSources = ndiSources
    }
}

public struct AudioSourceSelectRequest: Codable, Equatable, Sendable {
    public let type: AudioSourceType
    public let identifier: String?
    public let channelOffset: Int?

    public init(type: AudioSourceType, identifier: String? = nil, channelOffset: Int? = nil) {
        self.type = type
        self.identifier = identifier
        self.channelOffset = channelOffset
    }
}

public struct AudioSettingsPatchRequest: Codable, Equatable, Sendable {
    public let gainDb: Double?
    public let agcEnabled: Bool?
    public let isMuted: Bool?
    public let bassSensitivity: Double?
    public let midSensitivity: Double?
    public let trebleSensitivity: Double?

    public init(
        gainDb: Double? = nil,
        agcEnabled: Bool? = nil,
        isMuted: Bool? = nil,
        bassSensitivity: Double? = nil,
        midSensitivity: Double? = nil,
        trebleSensitivity: Double? = nil
    ) {
        self.gainDb = gainDb
        self.agcEnabled = agcEnabled
        self.isMuted = isMuted
        self.bassSensitivity = bassSensitivity
        self.midSensitivity = midSensitivity
        self.trebleSensitivity = trebleSensitivity
    }
}

public struct AudioLevels: Codable, Equatable, Sendable {
    public let rmsL: Double
    public let rmsR: Double
    public let peakL: Double
    public let peakR: Double
    public let bass: Double
    public let mid: Double
    public let treble: Double
    public let isSilent: Bool

    public init(
        rmsL: Double,
        rmsR: Double,
        peakL: Double,
        peakR: Double,
        bass: Double,
        mid: Double,
        treble: Double,
        isSilent: Bool
    ) {
        self.rmsL = rmsL
        self.rmsR = rmsR
        self.peakL = peakL
        self.peakR = peakR
        self.bass = bass
        self.mid = mid
        self.treble = treble
        self.isSilent = isSilent
    }
}
