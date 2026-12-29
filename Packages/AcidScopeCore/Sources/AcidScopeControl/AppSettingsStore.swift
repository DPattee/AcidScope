import AcidScopeProtocol
import AcidScopeRender
import Foundation

public enum UIThemeMode: String, CaseIterable, Identifiable, Sendable {
    case jazz
    case outrun
    case nativeMac

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .jazz: return "Jazz"
        case .outrun: return "Outrun"
        case .nativeMac: return "Native macOS"
        }
    }

    public var shortLabel: String {
        switch self {
        case .jazz: return "Jazz"
        case .outrun: return "Outrun"
        case .nativeMac: return "Native"
        }
    }

    public var eraSubtitle: String {
        switch self {
        case .jazz: return "90s Solo Cup Swoosh"
        case .outrun: return "80s Synthwave Sunset"
        case .nativeMac: return "Adaptive macOS System"
        }
    }
}

public enum UIAppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case dark
    case light
    case system

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        case .system: return "System"
        }
    }
}

public struct RemoteControlSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var port: UInt16
    public var localhostOnly: Bool
    public var bonjourEnabled: Bool
    public var serverName: String

    public init(
        enabled: Bool = true,
        port: UInt16 = AcidScopeBonjourConstants.defaultPort,
        localhostOnly: Bool = false,
        bonjourEnabled: Bool = true,
        serverName: String = RemoteControlSettings.defaultServerName()
    ) {
        self.enabled = enabled
        self.port = port
        self.localhostOnly = localhostOnly
        self.bonjourEnabled = bonjourEnabled
        self.serverName = serverName
    }

    public static func defaultServerName() -> String {
        let hostName = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if hostName.isEmpty {
            return "AcidScope"
        }
        return "\(hostName) — AcidScope"
    }
}

public struct PersistedAppSettings: Codable, Equatable, Sendable {
    public var playback: PlaybackState
    public var audioSettings: AudioSettings
    public var audioSourceType: AudioSourceType?
    public var audioSourceIdentifier: String?
    public var audioSourceDisplayName: String?
    public var audioChannelOffset: Int
    public var renderResolutionPreset: RenderResolutionPreset
    public var aspectScalingMode: AspectScalingMode
    public var localDisplayMode: LocalDisplayMode
    public var localDisplayId: String?
    public var hudMode: HUDMode
    public var hudDurationSec: Double
    public var targetFPS: Int
    public var ndiDiscoveryGroups: String?
    public var ndiDiscoveryExtraIPs: String?
    public var ndiVideo: NDIVideoState
    public var ndiMatchCanvasResolution: Bool
    public var remoteControl: RemoteControlSettings

    public init(
        playback: PlaybackState = PlaybackState(),
        audioSettings: AudioSettings = AudioSettings(),
        audioSourceType: AudioSourceType? = nil,
        audioSourceIdentifier: String? = nil,
        audioSourceDisplayName: String? = nil,
        audioChannelOffset: Int = 0,
        renderResolutionPreset: RenderResolutionPreset = .auto,
        aspectScalingMode: AspectScalingMode = .aspectFill,
        localDisplayMode: LocalDisplayMode = .windowed,
        localDisplayId: String? = nil,
        hudMode: HUDMode = .auto,
        hudDurationSec: Double = 4.0,
        targetFPS: Int = 60,
        ndiDiscoveryGroups: String? = nil,
        ndiDiscoveryExtraIPs: String? = nil,
        ndiVideo: NDIVideoState = NDIVideoState(),
        ndiMatchCanvasResolution: Bool = false,
        remoteControl: RemoteControlSettings = RemoteControlSettings()
    ) {
        self.playback = playback
        self.audioSettings = audioSettings
        self.audioSourceType = audioSourceType
        self.audioSourceIdentifier = audioSourceIdentifier
        self.audioSourceDisplayName = audioSourceDisplayName
        self.audioChannelOffset = audioChannelOffset
        self.renderResolutionPreset = renderResolutionPreset
        self.aspectScalingMode = aspectScalingMode
        self.localDisplayMode = localDisplayMode
        self.localDisplayId = localDisplayId
        self.hudMode = hudMode
        self.hudDurationSec = hudDurationSec
        self.targetFPS = targetFPS
        self.ndiDiscoveryGroups = ndiDiscoveryGroups
        self.ndiDiscoveryExtraIPs = ndiDiscoveryExtraIPs
        self.ndiVideo = ndiVideo
        self.ndiMatchCanvasResolution = ndiMatchCanvasResolution
        self.remoteControl = remoteControl
    }

    private enum CodingKeys: String, CodingKey {
        case playback
        case audioSettings
        case audioSourceType
        case audioSourceIdentifier
        case audioSourceDisplayName
        case audioChannelOffset
        case renderResolutionPreset
        case aspectScalingMode
        case localDisplayMode
        case localDisplayId
        case hudMode
        case hudDurationSec
        case targetFPS
        case ndiDiscoveryGroups
        case ndiDiscoveryExtraIPs
        case ndiVideo
        case ndiMatchCanvasResolution
        case remoteControl
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.playback = try container.decode(PlaybackState.self, forKey: .playback)
        self.audioSettings = try container.decode(AudioSettings.self, forKey: .audioSettings)
        self.audioSourceType = try container.decodeIfPresent(AudioSourceType.self, forKey: .audioSourceType)
        self.audioSourceIdentifier = try container.decodeIfPresent(String.self, forKey: .audioSourceIdentifier)
        self.audioSourceDisplayName = try container.decodeIfPresent(String.self, forKey: .audioSourceDisplayName)
        self.audioChannelOffset = try container.decode(Int.self, forKey: .audioChannelOffset)
        self.renderResolutionPreset = try container.decode(RenderResolutionPreset.self, forKey: .renderResolutionPreset)
        self.aspectScalingMode = try container.decode(AspectScalingMode.self, forKey: .aspectScalingMode)
        self.localDisplayMode = try container.decode(LocalDisplayMode.self, forKey: .localDisplayMode)
        self.localDisplayId = try container.decodeIfPresent(String.self, forKey: .localDisplayId)
        self.hudMode = try container.decode(HUDMode.self, forKey: .hudMode)
        self.hudDurationSec = try container.decodeIfPresent(Double.self, forKey: .hudDurationSec) ?? 4.0
        self.targetFPS = try container.decode(Int.self, forKey: .targetFPS)
        self.ndiDiscoveryGroups = try container.decodeIfPresent(String.self, forKey: .ndiDiscoveryGroups)
        self.ndiDiscoveryExtraIPs = try container.decodeIfPresent(String.self, forKey: .ndiDiscoveryExtraIPs)
        self.ndiVideo = try container.decodeIfPresent(NDIVideoState.self, forKey: .ndiVideo) ?? NDIVideoState()
        self.ndiMatchCanvasResolution = try container.decodeIfPresent(Bool.self, forKey: .ndiMatchCanvasResolution) ?? false
        self.remoteControl = try container.decodeIfPresent(RemoteControlSettings.self, forKey: .remoteControl) ?? RemoteControlSettings()
    }
}

/// Encapsulates `UserDefaults` persistence for theme, appearance, server identity, and `PersistedAppSettings`.
final class AppSettingsStore {
    private static let themeModeDefaultsKey = "AcidScope.uiThemeMode"
    private static let appearanceModeDefaultsKey = "AcidScope.uiAppearanceMode"
    private static let appSettingsDefaultsKey = "AcidScope.appSettings.v1"
    private static let serverIdDefaultsKey = "AcidScope.serverId.v1"

    private let userDefaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(userDefaults: UserDefaults) {
        self.userDefaults = userDefaults
    }

    func loadOrCreateServerId() -> String {
        if let existing = userDefaults.string(forKey: Self.serverIdDefaultsKey), !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString.lowercased()
        userDefaults.set(generated, forKey: Self.serverIdDefaultsKey)
        return generated
    }

    func loadThemeMode() -> UIThemeMode {
        guard let raw = userDefaults.string(forKey: Self.themeModeDefaultsKey),
              let mode = UIThemeMode(rawValue: raw) else {
            return .jazz
        }
        return mode
    }

    func saveThemeMode(_ mode: UIThemeMode) {
        userDefaults.set(mode.rawValue, forKey: Self.themeModeDefaultsKey)
    }

    func loadAppearanceMode() -> UIAppearanceMode {
        guard let raw = userDefaults.string(forKey: Self.appearanceModeDefaultsKey),
              let mode = UIAppearanceMode(rawValue: raw) else {
            return .dark
        }
        return mode
    }

    func saveAppearanceMode(_ mode: UIAppearanceMode) {
        userDefaults.set(mode.rawValue, forKey: Self.appearanceModeDefaultsKey)
    }

    func loadAppSettings() -> PersistedAppSettings? {
        guard let data = userDefaults.data(forKey: Self.appSettingsDefaultsKey) else { return nil }
        return try? decoder.decode(PersistedAppSettings.self, from: data)
    }

    func saveAppSettings(_ settings: PersistedAppSettings) {
        if let encoded = try? encoder.encode(settings) {
            userDefaults.set(encoded, forKey: Self.appSettingsDefaultsKey)
        }
    }
}
