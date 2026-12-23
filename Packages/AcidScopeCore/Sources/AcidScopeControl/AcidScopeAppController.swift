import AcidScopeAudio
import AcidScopePresets
import AcidScopeProtocol
import AcidScopeRender
import AppKit
import CoreGraphics
import Foundation
import Observation
import OSLog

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
        localhostOnly: Bool = true,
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

/// Central `@MainActor @Observable` coordinator wiring audio capture, render thread,
/// preset library, display enumeration, and window/HUD state for `AcidScopeMac`.
@MainActor
@Observable
public final class AcidScopeAppController {
    public let audioEngine: AudioEngineManager
    public let surfacePool: IOSurfacePool?
    public let renderCoordinator: RenderCoordinator?
    public let ndiVideoSink: NDIVideoSendSink?
    public let snapshotEncoder: SnapshotEncoder?
    public let presetManager: PresetManager
    public let displaySleepManager = DisplaySleepManager()
    public let serverId: String
    public let authProvider: any ControlAuthProvider
    public let webSocketHub: WebSocketHub
    public private(set) var controlAPIServer: ControlAPIServer?

    private let userDefaults: UserDefaults
    private let autoStartControlServer: Bool
    private var isRestoringSettings = false
    private var savedAudioSource: (type: AudioSourceType, identifier: String?, displayName: String?, channelOffset: Int)?
    private enum NDIActivityMode: Equatable {
        case none
        case standby
        case streaming
    }

    private var ndiActivityToken: NSObjectProtocol?
    private var ndiActivityMode: NDIActivityMode = .none
    private var visualizerDisplaySyncRequested = false
    private var lastBroadcastPlaylists: [PresetPlaylist] = []

    nonisolated private static let logger = Logger(subsystem: "com.acidscope.mac", category: "controller")
    private static let themeModeDefaultsKey = "AcidScope.uiThemeMode"
    private static let appearanceModeDefaultsKey = "AcidScope.uiAppearanceMode"
    private static let appSettingsDefaultsKey = "AcidScope.appSettings.v1"
    private static let serverIdDefaultsKey = "AcidScope.serverId.v1"

    // Observable UI state
    public var themeMode: UIThemeMode = .jazz {
        didSet {
            guard !isRestoringSettings else { return }
            userDefaults.set(themeMode.rawValue, forKey: Self.themeModeDefaultsKey)
        }
    }
    public var appearanceMode: UIAppearanceMode = .dark {
        didSet {
            guard !isRestoringSettings else { return }
            userDefaults.set(appearanceMode.rawValue, forKey: Self.appearanceModeDefaultsKey)
        }
    }
    public var playback = PlaybackState()
    public var presets: [PresetInfo] = []
    public var folders: [String] = []
    public var userPresetFolders: [URL] = []
    public var playlists: [PresetPlaylist] = []
    public var activePlaylistId: String?
    public var availableTags: [TagSummary] = []
    public private(set) var libraryRevision: Int = 0
    public var activePlaylist: PresetPlaylist? {
        activePlaylistId.flatMap { id in playlists.first { $0.id == id } }
    }
    public var currentPreset: PresetInfo?
    public var audioDevices: [AudioInputDevice] = []
    public var runningAudioApps: [RunningAudioApp] = []
    public var ndiSources: [NDISourceDescriptor] = []
    public var ndiDiscoveryGroups: String?
    public var ndiDiscoveryExtraIPs: String?
    public var audioPermissionStatus: AudioPermissionStatus = .unknown
    public var activeAudioSource: ActiveAudioSource = ActiveAudioSource(type: .inputDevice, displayName: "Stopped")
    public var audioSettings = AudioSettings()
    public var audioLevels = AudioLevels(rmsL: 0, rmsR: 0, peakL: 0, peakR: 0, bass: 0, mid: 0, treble: 0, isSilent: true)
    public var metrics = RenderMetrics()
    public var displays: [DisplayDescriptor] = []
    public var localVideo = LocalVideoState(enabled: false, mode: .windowed, hudMode: .auto, fps: 60)
    public var ndiVideo = NDIVideoState()
    public var ndiMatchCanvasResolution: Bool = false
    public private(set) var ndiActiveSourceName: String?
    public var isNDIStreamingActive: Bool {
        ndiVideo.enabled && (!ndiVideo.pauseWhenNoReceivers || ndiVideo.receiverCount > 0)
    }
    public var ndiEstimatedBandwidthMbps: Double {
        NDIVideoSendSink.estimatedBandwidthMbps(for: ndiVideo)
    }
    public var renderResolutionPreset: RenderResolutionPreset = .auto
    public private(set) var renderWidth: Int = 1280
    public private(set) var renderHeight: Int = 720
    public var aspectScalingMode: AspectScalingMode = .aspectFill {
        didSet {
            ndiVideoSink?.updateScalingMode(aspectScalingMode)
            guard !isRestoringSettings else { return }
            persistAppSettings()
        }
    }
    public var isVisualizerOpen: Bool = false
    public private(set) var isControlPreviewVisible: Bool = false
    public private(set) var isVisualizerVisible: Bool = false
    public private(set) var visualizerScreenMaxFPS: Int?
    public var isRenderIdle: Bool { !isControlPreviewVisible && !isVisualizerVisible && !isNDIStreamingActive }
    public var effectiveLocalDisplayFPS: Double {
        if let screenMax = visualizerScreenMaxFPS, screenMax > 0 {
            return Double(min(localVideo.fps, screenMax))
        }
        return Double(localVideo.fps)
    }
    public var shouldUseDisplaySync: Bool {
        guard isVisualizerVisible else { return false }
        guard ndiVideo.enabled else { return true }
        let localFPS = effectiveLocalDisplayFPS
        let ndiFPS = max(1.0, ndiVideo.fps)
        if ndiFPS > localFPS + 0.05 {
            return false
        }
        let ratio = localFPS / ndiFPS
        let nearest = ratio.rounded()
        return nearest >= 1.0 && abs(ratio - nearest) < 0.0005
    }
    public var hudVisible: Bool = false
    public var hudDurationSec: Double = 4.0
    public var lastError: String?
    public var presetToastID: Int = 0

    // Remote control observable state
    public var remoteControlSettings = RemoteControlSettings()
    public private(set) var isControlServerRunning: Bool = false
    public private(set) var controlServerBoundPort: UInt16?
    public private(set) var controlServerError: String?
    public private(set) var activeWebSocketCount: Int = 0

    public var apiDisplayHost: String {
        "127.0.0.1"
    }

    public var apiDisplayURL: String {
        let port = controlServerBoundPort ?? remoteControlSettings.port
        return "http://\(apiDisplayHost):\(port)"
    }

    private var hudHideTask: Task<Void, Never>?
    private var ndiHUDToastVisible: Bool = false
    private var ndiHUDHideTask: Task<Void, Never>?
    private var resizeDebounceTask: Task<Void, Never>?
    private var controlServerTask: Task<Void, Never>?
    private var lastVisualizerDrawableSize: CGSize = .zero
    private var lastVisualizerNativeDisplaySize: CGSize?
    private var hasBootstrapped = false

    public var onToggleVisualizerWindow: ((Bool) -> Void)?
    public var onApplyVisualizerMode: ((LocalDisplayMode, String?) -> Void)?

    public init(
        userDefaults: UserDefaults = .standard,
        presetStoreURL: URL = PresetStore.defaultStoreURL(),
        autoStartControlServer: Bool = true,
        authProvider: (any ControlAuthProvider)? = nil
    ) {
        self.userDefaults = userDefaults
        self.autoStartControlServer = autoStartControlServer
        self.authProvider = authProvider ?? LocalDevelopmentAuthProvider()
        self.isRestoringSettings = true

        let resolvedServerId: String
        if let existingServerId = userDefaults.string(forKey: Self.serverIdDefaultsKey), !existingServerId.isEmpty {
            resolvedServerId = existingServerId
        } else {
            let newId = UUID().uuidString.lowercased()
            userDefaults.set(newId, forKey: Self.serverIdDefaultsKey)
            resolvedServerId = newId
        }
        self.serverId = resolvedServerId

        if let savedThemeRaw = userDefaults.string(forKey: Self.themeModeDefaultsKey),
           let savedTheme = UIThemeMode(rawValue: savedThemeRaw) {
            self.themeMode = savedTheme
        }
        if let savedAppearanceRaw = userDefaults.string(forKey: Self.appearanceModeDefaultsKey),
           let savedAppearance = UIAppearanceMode(rawValue: savedAppearanceRaw) {
            self.appearanceMode = savedAppearance
        }

        self.audioEngine = AudioEngineManager()
        let bundledURL = Self.findBundledPresetsDirectory()
        self.presetManager = PresetManager(bundledFolder: bundledURL, storeURL: presetStoreURL)
        self.userPresetFolders = self.presetManager.userFolders
        self.playlists = self.presetManager.playlists
        self.lastBroadcastPlaylists = self.presetManager.playlists
        self.activePlaylistId = self.presetManager.activePlaylistId
        self.availableTags = self.presetManager.allTags()

        var initialFPS = 60
        if let data = userDefaults.data(forKey: Self.appSettingsDefaultsKey),
           let saved = try? JSONDecoder().decode(PersistedAppSettings.self, from: data) {
            let restoredPlayback = PlaybackState(
                isPaused: false,
                isPresetLocked: saved.playback.isPresetLocked,
                isShuffled: saved.playback.isShuffled,
                presetDurationSec: saved.playback.presetDurationSec,
                softCutDurationSec: saved.playback.softCutDurationSec,
                beatSensitivity: saved.playback.beatSensitivity,
                hardCutEnabled: saved.playback.hardCutEnabled,
                hardCutSensitivity: saved.playback.hardCutSensitivity,
                hardCutDurationSec: saved.playback.hardCutDurationSec,
                meshWidth: saved.playback.meshWidth,
                meshHeight: saved.playback.meshHeight
            )
            self.playback = restoredPlayback
            self.presetManager.isShuffled = restoredPlayback.isShuffled
            let restoredAudioSettings = AudioSettings(
                gainDb: saved.audioSettings.gainDb.isFinite ? min(max(saved.audioSettings.gainDb, -24.0), 24.0) : 0.0,
                agcEnabled: saved.audioSettings.agcEnabled,
                isMuted: saved.audioSettings.isMuted,
                bassSensitivity: saved.audioSettings.bassSensitivity.isFinite ? min(max(saved.audioSettings.bassSensitivity, 0.0), 3.0) : 1.0,
                midSensitivity: saved.audioSettings.midSensitivity.isFinite ? min(max(saved.audioSettings.midSensitivity, 0.0), 3.0) : 1.0,
                trebleSensitivity: saved.audioSettings.trebleSensitivity.isFinite ? min(max(saved.audioSettings.trebleSensitivity, 0.0), 3.0) : 1.0
            )
            self.audioSettings = restoredAudioSettings
            self.audioEngine.updateSettings(restoredAudioSettings)
            if let sourceType = saved.audioSourceType {
                self.savedAudioSource = (
                    type: sourceType,
                    identifier: saved.audioSourceIdentifier,
                    displayName: saved.audioSourceDisplayName,
                    channelOffset: saved.audioChannelOffset
                )
            }
            self.renderResolutionPreset = saved.renderResolutionPreset
            self.aspectScalingMode = saved.aspectScalingMode
            let clampedFPS = max(1, min(saved.targetFPS, 120))
            initialFPS = clampedFPS
            self.localVideo = LocalVideoState(
                enabled: false,
                mode: saved.localDisplayMode,
                displayId: saved.localDisplayId,
                hudMode: saved.hudMode,
                fps: clampedFPS
            )
            self.hudDurationSec = min(max(saved.hudDurationSec, 1.0), 15.0)
            self.ndiDiscoveryGroups = Self.normalizedOptionalString(saved.ndiDiscoveryGroups)
            self.ndiDiscoveryExtraIPs = Self.normalizedOptionalString(saved.ndiDiscoveryExtraIPs)
            self.ndiVideo = NDIVideoState(
                enabled: saved.ndiVideo.enabled,
                streamName: saved.ndiVideo.streamName,
                groups: saved.ndiVideo.groups,
                width: max(16, saved.ndiVideo.width & ~1),
                height: max(16, saved.ndiVideo.height & ~1),
                fps: max(1.0, min(saved.ndiVideo.fps, 120.0)),
                pixelFormat: saved.ndiVideo.pixelFormat,
                includeAudio: saved.ndiVideo.includeAudio,
                hudBurnIn: saved.ndiVideo.hudBurnIn,
                pauseWhenNoReceivers: saved.ndiVideo.pauseWhenNoReceivers,
                receiverCount: 0
            )
            self.ndiMatchCanvasResolution = saved.ndiMatchCanvasResolution
            self.remoteControlSettings = saved.remoteControl
        }

        let pool = IOSurfacePool()
        self.surfacePool = pool
        if let pool {
            self.snapshotEncoder = SnapshotEncoder(surfacePool: pool)
            self.renderCoordinator = RenderCoordinator(
                surfacePool: pool,
                ringBuffer: audioEngine.ringBuffer,
                audioRouter: audioEngine.router,
                width: 1280,
                height: 720,
                targetFPS: initialFPS
            )
            self.ndiVideoSink = NDIVideoSendSink(surfacePool: pool)
        } else {
            self.snapshotEncoder = nil
            self.renderCoordinator = nil
            self.ndiVideoSink = nil
        }

        self.webSocketHub = WebSocketHub()

        self.isRestoringSettings = false
        self.controlAPIServer = ControlAPIServer(
            authProvider: self.authProvider,
            webSocketHub: self.webSocketHub,
            handlers: self.makeControlAPIHandlers()
        )
        wireCallbacks()
    }

    public func bootstrap() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        refreshDisplays()
        refreshAudioDevices()
        rescanPresets()
        audioEngine.updateNDIDiscovery(groups: ndiDiscoveryGroups, extraIPs: ndiDiscoveryExtraIPs)
        audioEngine.startNDIDiscovery()
        ndiSources = audioEngine.availableNDISources()

        if let renderCoordinator {
            do {
                try renderCoordinator.start()
                renderCoordinator.applyPlaybackState(playback)
                renderCoordinator.setTargetFPS(effectiveTargetFPS())
                if let first = presetManager.next() {
                    currentPreset = first.info
                    renderCoordinator.loadPreset(at: first.url.path, transition: .hard)
                    triggerHUDToast()
                } else if presetManager.activePlaylistId != nil {
                    _ = presetManager.setActivePlaylist(id: nil)
                    syncPresetLibraryState()
                    if let fallback = presetManager.next() {
                        currentPreset = fallback.info
                        renderCoordinator.loadPreset(at: fallback.url.path, transition: .hard)
                        triggerHUDToast()
                    }
                }
                applyResolvedRenderSize(immediate: true)
                updateRenderIdleState()
            } catch {
                lastError = "Render engine failed to start: \(error)"
            }
        } else {
            lastError = "No Metal device available."
        }

        // Restore persisted audio source if available, else start default input device
        if let saved = savedAudioSource {
            switch saved.type {
            case .systemTap:
                selectSystemAudioTap()
            case .appTap:
                if let id = saved.identifier,
                   runningAudioApps.contains(where: { ($0.bundleId ?? String($0.pid)) == id || $0.name == id }) {
                    selectAppAudioTap(bundleIdOrPid: id, displayName: saved.displayName)
                } else if let defaultDevice = audioDevices.first(where: { $0.isDefault }) ?? audioDevices.first {
                    selectInputDevice(uid: defaultDevice.uid, channelOffset: 0)
                }
            case .inputDevice:
                if let id = saved.identifier, audioDevices.contains(where: { $0.uid == id }) {
                    selectInputDevice(uid: id, channelOffset: saved.channelOffset)
                } else if let defaultDevice = audioDevices.first(where: { $0.isDefault }) ?? audioDevices.first {
                    selectInputDevice(uid: defaultDevice.uid, channelOffset: 0)
                }
            case .ndi:
                if let id = saved.identifier, !id.isEmpty {
                    selectNDIAudioSource(name: id, channelOffset: saved.channelOffset)
                } else if let defaultDevice = audioDevices.first(where: { $0.isDefault }) ?? audioDevices.first {
                    selectInputDevice(uid: defaultDevice.uid, channelOffset: 0)
                }
            }
        } else if let defaultDevice = audioDevices.first(where: { $0.isDefault }) ?? audioDevices.first {
            selectInputDevice(uid: defaultDevice.uid, channelOffset: 0)
        }

        ndiVideoSink?.updateScalingMode(aspectScalingMode)
        if ndiVideo.enabled {
            applyNDIVideoConfiguration()
        }
        syncNDIHUDBurnIn()
        updateNDIActivityAssertion()
        updateDisplaySleepAssertion()

        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.autoStartControlServer && self.remoteControlSettings.enabled {
                await self.startControlServerAsync()
            }
        }

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshDisplays()
            }
        }
    }

    public func shutdown() {
        hudHideTask?.cancel()
        ndiHUDHideTask?.cancel()
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        controlServerTask?.cancel()
        controlServerTask = nil
        let server = controlAPIServer
        Task {
            await server?.stop()
        }
        isControlServerRunning = false
        controlServerBoundPort = nil
        ndiVideoSink?.stop()
        releaseNDIActivityAssertion()
        audioEngine.stopNDIDiscovery()
        audioEngine.stopAll()
        renderCoordinator?.stop()
        displaySleepManager.allowSleep()
    }

    // MARK: - Presets, Playlists & Tags

    private func syncPresetLibraryState() {
        presets = presetManager.list()
        folders = presetManager.folders()
        userPresetFolders = presetManager.userFolders
        let updatedPlaylists = presetManager.playlists
        playlists = updatedPlaylists
        activePlaylistId = presetManager.activePlaylistId
        availableTags = presetManager.allTags()
        currentPreset = presetManager.currentPreset
        libraryRevision &+= 1
        syncNDIHUDBurnIn()
        if updatedPlaylists != lastBroadcastPlaylists {
            lastBroadcastPlaylists = updatedPlaylists
            broadcastWebSocketEvent(.playlistsUpdated(updatedPlaylists))
        }
    }

    public func rescanPresets() {
        _ = presetManager.rescan()
        syncPresetLibraryState()
    }

    public func addPresetFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Preset Folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                _ = try await presetManager.addUserFolder(url)
                syncPresetLibraryState()
            } catch {
                lastError = "Failed to add folder: \(error)"
            }
        }
    }

    public func removePresetFolder(_ url: URL) {
        Task {
            do {
                _ = try await presetManager.removeUserFolder(url)
                syncPresetLibraryState()
            } catch {
                lastError = "Failed to remove folder: \(error)"
            }
        }
    }

    public func selectPreset(
        id: String,
        playlistId: String? = nil,
        updateActivePlaylist: Bool = false,
        transition: TransitionType = .soft
    ) {
        if updateActivePlaylist {
            _ = presetManager.setActivePlaylist(id: playlistId)
        }
        guard let selected = presetManager.select(id: id) else {
            if updateActivePlaylist {
                syncPresetLibraryState()
            }
            return
        }
        syncPresetLibraryState()
        renderCoordinator?.loadPreset(at: selected.url.path, transition: transition)
        triggerHUDToast()
        broadcastPresetChanged(transition: transition)
    }

    public func nextPreset(transition: TransitionType = .soft) {
        guard let selected = presetManager.next() else { return }
        syncPresetLibraryState()
        renderCoordinator?.loadPreset(at: selected.url.path, transition: transition)
        triggerHUDToast()
        broadcastPresetChanged(transition: transition)
    }

    public func previousPreset(transition: TransitionType = .soft) {
        guard let selected = presetManager.previous() else { return }
        syncPresetLibraryState()
        renderCoordinator?.loadPreset(at: selected.url.path, transition: transition)
        triggerHUDToast()
        broadcastPresetChanged(transition: transition)
    }

    public func randomPreset(favoritesOnly: Bool = false, transition: TransitionType = .soft) {
        guard let selected = presetManager.random(favoritesOnly: favoritesOnly) else { return }
        syncPresetLibraryState()
        renderCoordinator?.loadPreset(at: selected.url.path, transition: transition)
        triggerHUDToast()
        broadcastPresetChanged(transition: transition)
    }

    public func toggleFavorite(id: String? = nil) {
        guard let targetId = id ?? currentPreset?.id,
              presetManager.toggleFavorite(id: targetId) != nil else { return }
        syncPresetLibraryState()
        if targetId == currentPreset?.id {
            broadcastWebSocketEvent(.stateSnapshot(currentSnapshot()))
        }
    }

    public func unquarantinePreset(id: String) {
        _ = presetManager.unquarantine(id: id)
        syncPresetLibraryState()
    }

    @discardableResult
    public func createPlaylist(name: String, presetIds: [String] = []) -> PresetPlaylist? {
        guard let created = presetManager.createPlaylist(name: name, presetIds: presetIds) else { return nil }
        syncPresetLibraryState()
        return created
    }

    public func renamePlaylist(id: String, name: String) {
        guard presetManager.renamePlaylist(id: id, name: name) != nil else { return }
        syncPresetLibraryState()
    }

    @discardableResult
    public func duplicatePlaylist(id: String) -> PresetPlaylist? {
        guard let copy = presetManager.duplicatePlaylist(id: id) else { return nil }
        syncPresetLibraryState()
        return copy
    }

    public func deletePlaylist(id: String) {
        guard presetManager.deletePlaylist(id: id) else { return }
        syncPresetLibraryState()
    }

    public func addPresets(_ presetIds: [String], toPlaylist playlistId: String) {
        guard presetManager.addPresets(presetIds, toPlaylist: playlistId) != nil else { return }
        syncPresetLibraryState()
    }

    public func removePresets(_ presetIds: [String], fromPlaylist playlistId: String) {
        guard presetManager.removePresets(presetIds, fromPlaylist: playlistId) != nil else { return }
        syncPresetLibraryState()
    }

    public func setPlaylistPresets(playlistId: String, presetIds: [String]) {
        guard presetManager.setPlaylistPresets(playlistId: playlistId, presetIds: presetIds) != nil else { return }
        syncPresetLibraryState()
    }

    public func movePresets(inPlaylist playlistId: String, fromOffsets: IndexSet, toOffset: Int) {
        guard presetManager.movePresets(inPlaylist: playlistId, fromOffsets: fromOffsets, toOffset: toOffset) != nil else { return }
        syncPresetLibraryState()
    }

    public func moveVisiblePresets(
        inPlaylist playlistId: String,
        visiblePresetIds: [String],
        fromOffsets: IndexSet,
        toOffset: Int
    ) {
        guard presetManager.moveVisiblePresets(
            inPlaylist: playlistId,
            visiblePresetIds: visiblePresetIds,
            fromOffsets: fromOffsets,
            toOffset: toOffset
        ) != nil else { return }
        syncPresetLibraryState()
    }

    public func movePlaylists(fromOffsets: IndexSet, toOffset: Int) {
        guard presetManager.movePlaylists(fromOffsets: fromOffsets, toOffset: toOffset) else { return }
        syncPresetLibraryState()
    }

    public func activatePlaylist(id: String?, loadIfNeeded: Bool = true, transition: TransitionType = .soft) {
        guard presetManager.setActivePlaylist(id: id) else { return }
        syncPresetLibraryState()
        triggerHUDToast()
        var loadedNext = false
        if loadIfNeeded,
           let id,
           let playlist = presetManager.playlist(id: id) {
            let currentId = currentPreset?.id
            if currentId == nil || !playlist.presetIds.contains(currentId!) {
                nextPreset(transition: transition)
                loadedNext = true
            }
        }
        if !loadedNext {
            broadcastWebSocketEvent(.stateSnapshot(currentSnapshot()))
        }
    }

    public func setTags(_ tags: [String], for presetId: String) {
        guard presetManager.setTags(tags, for: presetId) != nil else { return }
        syncPresetLibraryState()
    }

    public func addTag(_ tag: String, to presetId: String) {
        guard presetManager.addTag(tag, to: presetId) != nil else { return }
        syncPresetLibraryState()
    }

    public func removeTag(_ tag: String, from presetId: String) {
        guard presetManager.removeTag(tag, from: presetId) != nil else { return }
        syncPresetLibraryState()
    }

    public func renameTag(from oldTag: String, to newTag: String) {
        guard presetManager.renameTag(from: oldTag, to: newTag) > 0 else { return }
        syncPresetLibraryState()
    }

    public func deleteTag(_ tag: String) {
        guard presetManager.deleteTag(tag) > 0 else { return }
        syncPresetLibraryState()
    }

    // MARK: - Playback

    public func updatePlayback(_ transform: (PlaybackState) -> PlaybackState) {
        let updated = transform(playback)
        playback = updated
        presetManager.isShuffled = updated.isShuffled
        renderCoordinator?.applyPlaybackState(updated)
        updateDisplaySleepAssertion()
        persistAppSettings()
        syncNDIHUDBurnIn()
        broadcastWebSocketEvent(.playbackUpdated(updated))
    }

    public func togglePause() {
        updatePlayback { p in
            PlaybackState(
                isPaused: !p.isPaused,
                isPresetLocked: p.isPresetLocked,
                isShuffled: p.isShuffled,
                presetDurationSec: p.presetDurationSec,
                softCutDurationSec: p.softCutDurationSec,
                beatSensitivity: p.beatSensitivity,
                hardCutEnabled: p.hardCutEnabled,
                hardCutSensitivity: p.hardCutSensitivity,
                hardCutDurationSec: p.hardCutDurationSec,
                meshWidth: p.meshWidth,
                meshHeight: p.meshHeight
            )
        }
    }

    public func toggleLock() {
        updatePlayback { p in
            PlaybackState(
                isPaused: p.isPaused,
                isPresetLocked: !p.isPresetLocked,
                isShuffled: p.isShuffled,
                presetDurationSec: p.presetDurationSec,
                softCutDurationSec: p.softCutDurationSec,
                beatSensitivity: p.beatSensitivity,
                hardCutEnabled: p.hardCutEnabled,
                hardCutSensitivity: p.hardCutSensitivity,
                hardCutDurationSec: p.hardCutDurationSec,
                meshWidth: p.meshWidth,
                meshHeight: p.meshHeight
            )
        }
        triggerHUDToast()
    }

    public func toggleShuffle() {
        updatePlayback { p in
            PlaybackState(
                isPaused: p.isPaused,
                isPresetLocked: p.isPresetLocked,
                isShuffled: !p.isShuffled,
                presetDurationSec: p.presetDurationSec,
                softCutDurationSec: p.softCutDurationSec,
                beatSensitivity: p.beatSensitivity,
                hardCutEnabled: p.hardCutEnabled,
                hardCutSensitivity: p.hardCutSensitivity,
                hardCutDurationSec: p.hardCutDurationSec,
                meshWidth: p.meshWidth,
                meshHeight: p.meshHeight
            )
        }
    }

    // MARK: - Audio

    public func refreshAudioDevices() {
        audioDevices = audioEngine.availableInputDevices()
        runningAudioApps = audioEngine.availableRunningApps()
        ndiSources = audioEngine.availableNDISources()
        broadcastWebSocketEvent(.audioSourcesChanged(currentAudioSourcesResponse()))
    }

    public func refreshAudioSources() {
        refreshAudioDevices()
        audioEngine.refreshNDISources()
    }

    public func refreshNDISources() {
        audioEngine.refreshNDISources()
        ndiSources = audioEngine.availableNDISources()
    }

    public func updateNDIDiscovery(groups: String?, extraIPs: String?) {
        let normalizedGroups = Self.normalizedOptionalString(groups)
        let normalizedExtraIPs = Self.normalizedOptionalString(extraIPs)
        ndiDiscoveryGroups = normalizedGroups
        ndiDiscoveryExtraIPs = normalizedExtraIPs
        audioEngine.updateNDIDiscovery(groups: normalizedGroups, extraIPs: normalizedExtraIPs)
        persistAppSettings()
    }

    public func selectNDIAudioSource(name: String, urlAddress: String? = nil, channelOffset: Int = 0) {
        do {
            let source = try audioEngine.selectNDISource(name: name, urlAddress: urlAddress, channelOffset: channelOffset)
            activeAudioSource = source
            lastError = nil
            persistAppSettings()
            triggerHUDToast()
            syncNDIHUDBurnIn()
            broadcastWebSocketEvent(.audioUpdated(currentAudioState()))
        } catch {
            activeAudioSource = audioEngine.activeSource
            lastError = "Failed to connect to NDI audio source (\(name)): \(error)"
        }
    }

    public func selectSystemAudioTap() {
        do {
            let source = try audioEngine.selectSystemTap()
            activeAudioSource = source
            audioPermissionStatus = audioEngine.permissionStatus
            if let sr = source.sampleRate {
                renderCoordinator?.setAudioSampleRate(sr)
            }
            lastError = nil
            persistAppSettings()
            triggerHUDToast()
            broadcastWebSocketEvent(.audioUpdated(currentAudioState()))
        } catch {
            activeAudioSource = audioEngine.activeSource
            audioPermissionStatus = audioEngine.permissionStatus
            lastError = "Failed to start System Audio Tap: \(error)"
        }
    }

    public func selectAppAudioTap(bundleIdOrPid: String, displayName: String? = nil) {
        do {
            let source = try audioEngine.selectAppTap(bundleIdOrPid: bundleIdOrPid, displayName: displayName)
            activeAudioSource = source
            audioPermissionStatus = audioEngine.permissionStatus
            if let sr = source.sampleRate {
                renderCoordinator?.setAudioSampleRate(sr)
            }
            lastError = nil
            persistAppSettings()
            triggerHUDToast()
            broadcastWebSocketEvent(.audioUpdated(currentAudioState()))
        } catch {
            activeAudioSource = audioEngine.activeSource
            audioPermissionStatus = audioEngine.permissionStatus
            lastError = "Failed to tap app audio (\(displayName ?? bundleIdOrPid)): \(error)"
        }
    }

    public func openAudioCapturePrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public func selectInputDevice(uid: String?, channelOffset: Int = 0) {
        do {
            let source = try audioEngine.selectInputDevice(uid: uid, channelOffset: channelOffset)
            activeAudioSource = source
            if let sr = source.sampleRate {
                renderCoordinator?.setAudioSampleRate(sr)
            }
            lastError = nil
            persistAppSettings()
            triggerHUDToast()
            broadcastWebSocketEvent(.audioUpdated(currentAudioState()))
        } catch {
            activeAudioSource = audioEngine.activeSource
            audioPermissionStatus = audioEngine.permissionStatus
            lastError = "Failed to start audio input: \(error)"
        }
    }

    public func updateAudioSettings(_ settings: AudioSettings) {
        let clamped = AudioSettings(
            gainDb: settings.gainDb.isFinite ? min(max(settings.gainDb, -24.0), 24.0) : 0.0,
            agcEnabled: settings.agcEnabled,
            isMuted: settings.isMuted,
            bassSensitivity: settings.bassSensitivity.isFinite ? min(max(settings.bassSensitivity, 0.0), 3.0) : 1.0,
            midSensitivity: settings.midSensitivity.isFinite ? min(max(settings.midSensitivity, 0.0), 3.0) : 1.0,
            trebleSensitivity: settings.trebleSensitivity.isFinite ? min(max(settings.trebleSensitivity, 0.0), 3.0) : 1.0
        )
        let muteChanged = (audioSettings.isMuted != clamped.isMuted)
        audioSettings = clamped
        audioEngine.updateSettings(clamped)
        persistAppSettings()
        if muteChanged {
            triggerHUDToast()
        }
        broadcastWebSocketEvent(.audioUpdated(currentAudioState()))
    }

    public func updateAudioSettings(_ transform: (AudioSettings) -> AudioSettings) {
        updateAudioSettings(transform(audioSettings))
    }

    public func toggleMute() {
        updateAudioSettings { current in
            AudioSettings(
                gainDb: current.gainDb,
                agcEnabled: current.agcEnabled,
                isMuted: !current.isMuted,
                bassSensitivity: current.bassSensitivity,
                midSensitivity: current.midSensitivity,
                trebleSensitivity: current.trebleSensitivity
            )
        }
    }

    // MARK: - Video & Displays

    public func refreshDisplays() {
        var result: [DisplayDescriptor] = []
        let mainID = CGMainDisplayID()
        for screen in NSScreen.screens {
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let displayID = CGDirectDisplayID(num.uint32Value)
            let uuidString: String
            if let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() {
                uuidString = CFUUIDCreateString(kCFAllocatorDefault, uuid) as String
            } else {
                uuidString = String(displayID)
            }
            let scale = Double(screen.backingScaleFactor)
            result.append(
                DisplayDescriptor(
                    displayId: uuidString,
                    name: screen.localizedName,
                    width: Int((screen.frame.width * scale).rounded()),
                    height: Int((screen.frame.height * scale).rounded()),
                    scaleFactor: scale,
                    isMain: displayID == mainID
                )
            )
        }
        displays = result
        let savedDisplayValid = localVideo.displayId.map { id in result.contains(where: { $0.displayId == id }) } ?? false
        if !savedDisplayValid, let main = result.first(where: { $0.isMain }) ?? result.first {
            localVideo = LocalVideoState(
                enabled: localVideo.enabled,
                mode: localVideo.mode,
                displayId: main.displayId,
                hudMode: localVideo.hudMode,
                fps: localVideo.fps
            )
        }
        if isVisualizerOpen {
            setVisualizerScreenMaxFPS(screen(for: localVideo.displayId)?.maximumFramesPerSecond)
        }
    }

    public func setVisualizerOpen(_ open: Bool) {
        isVisualizerOpen = open
        localVideo = LocalVideoState(
            enabled: open,
            mode: localVideo.mode,
            displayId: localVideo.displayId,
            hudMode: localVideo.hudMode,
            fps: localVideo.fps
        )
        if open {
            if let target = screen(for: localVideo.displayId) {
                visualizerScreenMaxFPS = target.maximumFramesPerSecond > 0 ? target.maximumFramesPerSecond : nil
                if localVideo.mode == .fullscreen || localVideo.mode == .borderlessFullscreen {
                    let scale = target.backingScaleFactor
                    lastVisualizerDrawableSize = CGSize(
                        width: target.frame.width * scale,
                        height: target.frame.height * scale
                    )
                    lastVisualizerNativeDisplaySize = RenderResolutionResolver.nativePixelSize(for: target)
                    applyResolvedRenderSize(immediate: true)
                }
            }
            updateDisplaySyncState()
            updateDisplaySleepAssertion()
            renderCoordinator?.setTargetFPS(effectiveTargetFPS())
            onToggleVisualizerWindow?(true)
            onApplyVisualizerMode?(localVideo.mode, localVideo.displayId)
        } else {
            isVisualizerVisible = false
            visualizerDisplaySyncRequested = false
            updateDisplaySyncState()
            renderCoordinator?.setTargetFPS(effectiveTargetFPS())
            applyResolvedRenderSize(immediate: true)
            updateRenderIdleState()
            updateDisplaySleepAssertion()
            onToggleVisualizerWindow?(false)
        }
        broadcastWebSocketEvent(.videoUpdated(VideoState(local: localVideo, ndi: ndiVideo)))
    }

    public func setControlPreviewVisible(_ visible: Bool) {
        guard isControlPreviewVisible != visible else { return }
        isControlPreviewVisible = visible
        updateRenderIdleState()
    }

    public func setVisualizerVisible(_ visible: Bool) {
        guard isVisualizerVisible != visible else { return }
        isVisualizerVisible = visible
        updateDisplaySyncState()
        renderCoordinator?.setTargetFPS(effectiveTargetFPS())
        updateRenderIdleState()
    }

    public func setVisualizerScreenMaxFPS(_ maxFPS: Int?) {
        let normalized = maxFPS.flatMap { $0 > 0 ? $0 : nil }
        guard visualizerScreenMaxFPS != normalized else { return }
        visualizerScreenMaxFPS = normalized
        updateDisplaySyncState()
        renderCoordinator?.setTargetFPS(effectiveTargetFPS())
    }

    // MARK: - NDI Video Output

    public func setNDIVideoEnabled(_ enabled: Bool) {
        updateNDIVideo { current in
            NDIVideoState(
                enabled: enabled,
                streamName: current.streamName,
                groups: current.groups,
                width: current.width,
                height: current.height,
                fps: current.fps,
                pixelFormat: current.pixelFormat,
                includeAudio: current.includeAudio,
                hudBurnIn: current.hudBurnIn,
                pauseWhenNoReceivers: current.pauseWhenNoReceivers,
                receiverCount: enabled ? current.receiverCount : 0
            )
        }
    }

    public func toggleNDIVideo() {
        setNDIVideoEnabled(!ndiVideo.enabled)
    }

    public func updateNDIVideo(_ transform: (NDIVideoState) -> NDIVideoState) {
        let raw = transform(ndiVideo)
        let trimmedName = raw.streamName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedGroups = raw.groups?.trimmingCharacters(in: .whitespacesAndNewlines)
        let updated = NDIVideoState(
            enabled: raw.enabled,
            streamName: trimmedName.isEmpty ? "AcidScope" : trimmedName,
            groups: (trimmedGroups?.isEmpty == true) ? nil : trimmedGroups,
            width: max(16, raw.width & ~1),
            height: max(16, raw.height & ~1),
            fps: max(1.0, min(raw.fps, 120.0)),
            pixelFormat: raw.pixelFormat,
            includeAudio: raw.includeAudio,
            hudBurnIn: raw.hudBurnIn,
            pauseWhenNoReceivers: raw.pauseWhenNoReceivers,
            receiverCount: raw.enabled ? (ndiVideoSink?.receiverCount ?? 0) : 0
        )
        ndiVideo = updated
        applyNDIVideoConfiguration()
        applyResolvedRenderSize(immediate: true)
        renderCoordinator?.setTargetFPS(effectiveTargetFPS())
        updateDisplaySyncState()
        updateRenderIdleState()
        updateNDIActivityAssertion()
        syncNDIHUDBurnIn()
        persistAppSettings()
        broadcastWebSocketEvent(.videoUpdated(VideoState(local: localVideo, ndi: updated)))
    }

    private func applyNDIVideoConfiguration() {
        guard let ndiVideoSink else {
            if ndiVideo.enabled {
                lastError = "NDI output unavailable: Metal device could not initialize."
            }
            return
        }
        ndiVideoSink.updateConfiguration(ndiVideo)
        if !ndiVideo.enabled {
            ndiActiveSourceName = nil
            if ndiVideo.receiverCount != 0 {
                ndiVideo = NDIVideoState(
                    enabled: false,
                    streamName: ndiVideo.streamName,
                    groups: ndiVideo.groups,
                    width: ndiVideo.width,
                    height: ndiVideo.height,
                    fps: ndiVideo.fps,
                    pixelFormat: ndiVideo.pixelFormat,
                    includeAudio: ndiVideo.includeAudio,
                    hudBurnIn: ndiVideo.hudBurnIn,
                    pauseWhenNoReceivers: ndiVideo.pauseWhenNoReceivers,
                    receiverCount: 0
                )
            }
        }
    }

    public func setNDIMatchCanvasResolution(_ enabled: Bool) {
        guard ndiMatchCanvasResolution != enabled || (enabled && (ndiVideo.width != (renderWidth & ~1) || ndiVideo.height != (renderHeight & ~1))) else {
            return
        }
        ndiMatchCanvasResolution = enabled
        if enabled {
            syncNDIVideoToCanvasResolution()
        } else {
            persistAppSettings()
        }
    }

    private func syncNDIVideoToCanvasResolution() {
        let targetW = max(16, renderWidth & ~1)
        let targetH = max(16, renderHeight & ~1)
        guard ndiVideo.width != targetW || ndiVideo.height != targetH else {
            persistAppSettings()
            return
        }
        updateNDIVideo { current in
            NDIVideoState(
                enabled: current.enabled,
                streamName: current.streamName,
                groups: current.groups,
                width: targetW,
                height: targetH,
                fps: current.fps,
                pixelFormat: current.pixelFormat,
                includeAudio: current.includeAudio,
                hudBurnIn: current.hudBurnIn,
                pauseWhenNoReceivers: current.pauseWhenNoReceivers,
                receiverCount: current.receiverCount
            )
        }
    }

    func effectiveTargetFPS() -> Double {
        if isVisualizerOpen {
            let localFPS = effectiveLocalDisplayFPS
            guard ndiVideo.enabled else { return localFPS }
            let ndiFPS = max(1.0, ndiVideo.fps)
            if shouldUseDisplaySync {
                return localFPS
            }
            let multiplier = max(1.0, (localFPS / ndiFPS).rounded())
            return min(120.0, ndiFPS * multiplier)
        }
        if ndiVideo.enabled {
            return ndiVideo.fps
        }
        return Double(localVideo.fps)
    }

    private func updateDisplaySyncState() {
        renderCoordinator?.setDisplaySyncActive(visualizerDisplaySyncRequested && shouldUseDisplaySync)
    }

    private func updateNDIActivityAssertion() {
        let desiredMode: NDIActivityMode
        if isNDIStreamingActive {
            desiredMode = .streaming
        } else if ndiVideo.enabled {
            desiredMode = .standby
        } else {
            desiredMode = .none
        }

        guard desiredMode != ndiActivityMode else { return }
        releaseNDIActivityAssertion()

        switch desiredMode {
        case .none:
            break
        case .standby:
            ndiActivityToken = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep],
                reason: "AcidScope NDI standby receiver polling"
            )
            ndiActivityMode = .standby
        case .streaming:
            ndiActivityToken = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical],
                reason: "AcidScope active NDI video streaming"
            )
            ndiActivityMode = .streaming
        }
    }

    private func releaseNDIActivityAssertion() {
        if let token = ndiActivityToken {
            ProcessInfo.processInfo.endActivity(token)
            ndiActivityToken = nil
        }
        ndiActivityMode = .none
    }

    private func syncNDIHUDBurnIn() {
        guard let ndiVideoSink else { return }
        let burnState = NDIHUDBurnInState(
            title: currentPreset?.title ?? "AcidScope",
            author: currentPreset?.author ?? "Unknown",
            audioSourceName: activeAudioSource.displayName,
            playlistName: activePlaylist?.name,
            isLocked: playback.isPresetLocked,
            isMuted: audioSettings.isMuted,
            isVisible: ndiVideo.hudBurnIn && (hudVisible || ndiHUDToastVisible)
        )
        ndiVideoSink.updateHUDState(burnState)
    }

    private func updateRenderIdleState() {
        renderCoordinator?.setIdle(isRenderIdle)
    }

    public func setDisplayMode(_ mode: LocalDisplayMode, displayId: String? = nil) {
        let targetDisplay = displayId ?? localVideo.displayId
        localVideo = LocalVideoState(
            enabled: true,
            mode: mode,
            displayId: targetDisplay,
            hudMode: localVideo.hudMode,
            fps: localVideo.fps
        )
        if let target = screen(for: targetDisplay) {
            visualizerScreenMaxFPS = target.maximumFramesPerSecond > 0 ? target.maximumFramesPerSecond : nil
            if mode == .fullscreen || mode == .borderlessFullscreen {
                let scale = target.backingScaleFactor
                lastVisualizerDrawableSize = CGSize(
                    width: target.frame.width * scale,
                    height: target.frame.height * scale
                )
                lastVisualizerNativeDisplaySize = RenderResolutionResolver.nativePixelSize(for: target)
                applyResolvedRenderSize(immediate: true)
            }
        }
        if !isVisualizerOpen {
            isVisualizerOpen = true
            onToggleVisualizerWindow?(true)
        }
        updateDisplaySyncState()
        renderCoordinator?.setTargetFPS(effectiveTargetFPS())
        updateDisplaySleepAssertion()
        persistAppSettings()
        onApplyVisualizerMode?(mode, targetDisplay)
        broadcastWebSocketEvent(.videoUpdated(VideoState(local: localVideo, ndi: ndiVideo)))
    }

    public func recordLocalDisplayMode(_ mode: LocalDisplayMode) {
        guard localVideo.mode != mode else { return }
        localVideo = LocalVideoState(
            enabled: isVisualizerOpen,
            mode: mode,
            displayId: localVideo.displayId,
            hudMode: localVideo.hudMode,
            fps: localVideo.fps
        )
        persistAppSettings()
        broadcastWebSocketEvent(.videoUpdated(VideoState(local: localVideo, ndi: ndiVideo)))
    }

    public func setRenderResolutionPreset(_ preset: RenderResolutionPreset) {
        renderResolutionPreset = preset
        persistAppSettings()
        applyResolvedRenderSize(immediate: true)
    }

    public func updateVisualizerViewport(drawableSize: CGSize, screen: NSScreen?, immediate: Bool = false) {
        lastVisualizerDrawableSize = drawableSize
        lastVisualizerNativeDisplaySize = screen.flatMap { RenderResolutionResolver.nativePixelSize(for: $0) }
        if let screen {
            setVisualizerScreenMaxFPS(screen.maximumFramesPerSecond)
        }
        applyResolvedRenderSize(immediate: immediate)
    }

    public func setVisualizerDisplaySyncActive(_ active: Bool) {
        visualizerDisplaySyncRequested = active
        updateDisplaySyncState()
    }

    public func notifyVisualizerDidPresentFrame() {
        renderCoordinator?.notifyDisplayVSync()
    }

    private func applyResolvedRenderSize(immediate: Bool) {
        let headlessNDISize = ndiVideo.enabled ? (ndiVideo.width, ndiVideo.height) : nil
        let resolved = RenderResolutionResolver.resolve(
            preset: renderResolutionPreset,
            isVisualizerOpen: isVisualizerOpen,
            drawableSize: lastVisualizerDrawableSize,
            nativeDisplaySize: lastVisualizerNativeDisplaySize,
            headlessNDISize: headlessNDISize
        )
        guard resolved.width != renderWidth || resolved.height != renderHeight else {
            resizeDebounceTask?.cancel()
            resizeDebounceTask = nil
            return
        }
        resizeDebounceTask?.cancel()
        if immediate {
            resizeDebounceTask = nil
            renderWidth = resolved.width
            renderHeight = resolved.height
            renderCoordinator?.resize(width: resolved.width, height: resolved.height)
            if ndiMatchCanvasResolution {
                syncNDIVideoToCanvasResolution()
            }
        } else {
            resizeDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self else { return }
                let latestNDISize = self.ndiVideo.enabled ? (self.ndiVideo.width, self.ndiVideo.height) : nil
                let latest = RenderResolutionResolver.resolve(
                    preset: self.renderResolutionPreset,
                    isVisualizerOpen: self.isVisualizerOpen,
                    drawableSize: self.lastVisualizerDrawableSize,
                    nativeDisplaySize: self.lastVisualizerNativeDisplaySize,
                    headlessNDISize: latestNDISize
                )
                guard latest.width != self.renderWidth || latest.height != self.renderHeight else { return }
                self.renderWidth = latest.width
                self.renderHeight = latest.height
                self.renderCoordinator?.resize(width: latest.width, height: latest.height)
                if self.ndiMatchCanvasResolution {
                    self.syncNDIVideoToCanvasResolution()
                }
            }
        }
    }

    public func cycleHUDMode() {
        let next: HUDMode
        switch localVideo.hudMode {
        case .auto: next = .always
        case .always: next = .off
        case .off: next = .auto
        }
        localVideo = LocalVideoState(
            enabled: localVideo.enabled,
            mode: localVideo.mode,
            displayId: localVideo.displayId,
            hudMode: next,
            fps: localVideo.fps
        )
        persistAppSettings()
        applyHUDVisibility()
        broadcastWebSocketEvent(.videoUpdated(VideoState(local: localVideo, ndi: ndiVideo)))
    }

    public func setHUDMode(_ mode: HUDMode) {
        localVideo = LocalVideoState(
            enabled: localVideo.enabled,
            mode: localVideo.mode,
            displayId: localVideo.displayId,
            hudMode: mode,
            fps: localVideo.fps
        )
        persistAppSettings()
        applyHUDVisibility()
        broadcastWebSocketEvent(.videoUpdated(VideoState(local: localVideo, ndi: ndiVideo)))
    }

    public func setHUDDuration(_ seconds: Double) {
        hudDurationSec = min(max(seconds, 1.0), 15.0)
        persistAppSettings()
        if localVideo.hudMode == .auto && hudVisible {
            applyHUDVisibility()
        }
    }

    public func setTargetFPS(_ fps: Int) {
        localVideo = LocalVideoState(
            enabled: localVideo.enabled,
            mode: localVideo.mode,
            displayId: localVideo.displayId,
            hudMode: localVideo.hudMode,
            fps: fps
        )
        persistAppSettings()
        updateDisplaySyncState()
        renderCoordinator?.setTargetFPS(effectiveTargetFPS())
        broadcastWebSocketEvent(.videoUpdated(VideoState(local: localVideo, ndi: ndiVideo)))
    }

    public func screen(for displayId: String?) -> NSScreen? {
        guard let displayId else { return NSScreen.main ?? NSScreen.screens.first }
        for screen in NSScreen.screens {
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let id = CGDirectDisplayID(num.uint32Value)
            if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
                if (CFUUIDCreateString(kCFAllocatorDefault, uuid) as String) == displayId {
                    return screen
                }
            } else if String(id) == displayId {
                return screen
            }
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func persistAppSettings() {
        guard !isRestoringSettings else { return }
        let sourceType: AudioSourceType?
        let sourceIdentifier: String?
        let sourceDisplayName: String?
        let sourceChannelOffset: Int
        if activeAudioSource.displayName != "Stopped" {
            sourceType = activeAudioSource.type
            sourceIdentifier = activeAudioSource.identifier
            sourceDisplayName = activeAudioSource.displayName
            sourceChannelOffset = activeAudioSource.channelOffset
        } else {
            sourceType = savedAudioSource?.type
            sourceIdentifier = savedAudioSource?.identifier
            sourceDisplayName = savedAudioSource?.displayName
            sourceChannelOffset = savedAudioSource?.channelOffset ?? 0
        }
        let payload = PersistedAppSettings(
            playback: playback,
            audioSettings: audioSettings,
            audioSourceType: sourceType,
            audioSourceIdentifier: sourceIdentifier,
            audioSourceDisplayName: sourceDisplayName,
            audioChannelOffset: sourceChannelOffset,
            renderResolutionPreset: renderResolutionPreset,
            aspectScalingMode: aspectScalingMode,
            localDisplayMode: localVideo.mode,
            localDisplayId: localVideo.displayId,
            hudMode: localVideo.hudMode,
            hudDurationSec: hudDurationSec,
            targetFPS: localVideo.fps,
            ndiDiscoveryGroups: ndiDiscoveryGroups,
            ndiDiscoveryExtraIPs: ndiDiscoveryExtraIPs,
            ndiVideo: NDIVideoState(
                enabled: ndiVideo.enabled,
                streamName: ndiVideo.streamName,
                groups: ndiVideo.groups,
                width: ndiVideo.width,
                height: ndiVideo.height,
                fps: ndiVideo.fps,
                pixelFormat: ndiVideo.pixelFormat,
                includeAudio: ndiVideo.includeAudio,
                hudBurnIn: ndiVideo.hudBurnIn,
                pauseWhenNoReceivers: ndiVideo.pauseWhenNoReceivers,
                receiverCount: 0
            ),
            ndiMatchCanvasResolution: ndiMatchCanvasResolution,
            remoteControl: remoteControlSettings
        )
        if let encoded = try? JSONEncoder().encode(payload) {
            userDefaults.set(encoded, forKey: Self.appSettingsDefaultsKey)
        }
    }

    private func updateDisplaySleepAssertion() {
        if isVisualizerOpen && !playback.isPaused {
            displaySleepManager.preventSleep()
        } else {
            displaySleepManager.allowSleep()
        }
    }

    private func triggerHUDToast() {
        presetToastID &+= 1
        applyHUDVisibility()
        applyNDIHUDToast()
    }

    private func applyNDIHUDToast() {
        ndiHUDHideTask?.cancel()
        // Pulse the NDI burn-in toast independently even when the local HUD mode is `.off`.
        // Always auto-hide after `hudDurationSec` so switching local HUD from `.always` to `.off`
        // never leaves the NDI toast stuck visible.
        ndiHUDToastVisible = true
        syncNDIHUDBurnIn()
        let duration = hudDurationSec
        ndiHUDHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled, let self else { return }
            self.ndiHUDToastVisible = false
            self.syncNDIHUDBurnIn()
        }
    }

    private func applyHUDVisibility() {
        hudHideTask?.cancel()
        switch localVideo.hudMode {
        case .always:
            hudVisible = true
            syncNDIHUDBurnIn()
        case .off:
            hudVisible = false
            syncNDIHUDBurnIn()
        case .auto:
            hudVisible = true
            syncNDIHUDBurnIn()
            let duration = hudDurationSec
            hudHideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                guard !Task.isCancelled else { return }
                if self?.localVideo.hudMode == .auto {
                    self?.hudVisible = false
                    self?.syncNDIHUDBurnIn()
                }
            }
        }
    }

    // MARK: - Remote Control API, Bonjour & Auth

    public func currentSnapshot() -> AppStateSnapshot {
        let activePlaylist = self.activePlaylist
        return AppStateSnapshot(
            serverId: serverId,
            serverName: remoteControlSettings.serverName,
            updatedAt: Date(),
            playback: playback,
            currentPreset: currentPreset,
            historyIndex: presetManager.historyIndex,
            presetCount: presetManager.totalCount,
            activePlaylistId: activePlaylist?.id,
            activePlaylistSlug: activePlaylist?.slug,
            activePlaylistName: activePlaylist?.name,
            audio: currentAudioState(),
            video: VideoState(local: localVideo, ndi: ndiVideo),
            metrics: metrics
        )
    }

    public func currentAudioState() -> AudioState {
        AudioState(
            activeSource: activeAudioSource,
            settings: audioSettings,
            systemTapAvailable: true,
            permissionStatus: audioPermissionStatus,
            isSilent: audioLevels.isSilent
        )
    }

    public func currentAudioSourcesResponse() -> AudioSourcesResponse {
        AudioSourcesResponse(
            systemTapAvailable: true,
            permissionStatus: audioPermissionStatus,
            runningApps: runningAudioApps,
            inputDevices: audioDevices,
            ndiSources: ndiSources
        )
    }

    public func startControlServer() {
        controlServerTask?.cancel()
        controlServerTask = Task { @MainActor [weak self] in
            await self?.startControlServerAsync()
        }
    }

    @discardableResult
    public func startControlServerAsync(overridePort: UInt16? = nil) async -> UInt16? {
        guard let server = controlAPIServer else { return nil }
        controlServerError = nil

        let targetPort = overridePort ?? remoteControlSettings.port
        let host = remoteControlSettings.localhostOnly ? "127.0.0.1" : "0.0.0.0"

        do {
            let actualPort = try await server.start(host: host, port: targetPort)
            isControlServerRunning = true
            controlServerBoundPort = actualPort
            controlServerError = nil
            return actualPort
        } catch {
            isControlServerRunning = false
            controlServerBoundPort = nil
            controlServerError = error.localizedDescription
            return nil
        }
    }

    public func stopControlServer() {
        controlServerTask?.cancel()
        controlServerTask = nil
        guard let server = controlAPIServer else { return }
        controlServerTask = Task { @MainActor [weak self] in
            await server.stop()
            self?.isControlServerRunning = false
            self?.controlServerBoundPort = nil
        }
    }

    public func stopControlServerAsync() async {
        controlServerTask?.cancel()
        controlServerTask = nil
        await controlAPIServer?.stop()
        isControlServerRunning = false
        controlServerBoundPort = nil
    }

    public func updateRemoteControlSettings(_ settings: RemoteControlSettings, restartIfNeeded: Bool = true) {
        let clampedName = settings.serverName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = RemoteControlSettings(
            enabled: settings.enabled,
            port: settings.port == 0 ? AcidScopeBonjourConstants.defaultPort : settings.port,
            localhostOnly: settings.localhostOnly,
            bonjourEnabled: settings.bonjourEnabled,
            serverName: clampedName.isEmpty ? RemoteControlSettings.defaultServerName() : clampedName
        )
        remoteControlSettings = normalized
        persistAppSettings()

        guard restartIfNeeded else { return }
        if normalized.enabled {
            startControlServer()
        } else {
            stopControlServer()
        }
    }

    private func broadcastWebSocketEvent(_ event: WebSocketEvent) {
        let hub = webSocketHub
        Task {
            await hub.broadcast(event)
        }
    }

    private func broadcastPresetChanged(transition: TransitionType) {
        guard let preset = currentPreset else { return }
        let payload = PresetChangedPayload(
            currentPreset: preset,
            historyIndex: presetManager.historyIndex,
            transition: transition
        )
        broadcastWebSocketEvent(.presetChanged(payload))
    }

    private func makeControlAPIHandlers() -> ControlAPIHandlers {
        ControlAPIHandlers(
            getHealth: { [weak self] in
                await MainActor.run {
                    guard let self else {
                        return HealthResponse(serverId: "unknown", serverName: "AcidScope", version: "1.0")
                    }
                    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
                    return HealthResponse(
                        serverId: self.serverId,
                        serverName: self.remoteControlSettings.serverName,
                        version: version,
                        apiVersion: AcidScopeBonjourConstants.apiVersion,
                        authRequired: self.authProvider.authRequired
                    )
                }
            },
            getState: { [weak self] in
                await MainActor.run {
                    guard let self else {
                        return AppStateSnapshot(
                            serverId: "unknown",
                            serverName: "AcidScope",
                            audio: AudioState(activeSource: ActiveAudioSource(type: .inputDevice, displayName: "Stopped"))
                        )
                    }
                    return self.currentSnapshot()
                }
            },
            listPresets: { [weak self] query, folder, favoritesOnly, tag, playlistId, limit, offset in
                await MainActor.run {
                    guard let self else {
                        return PresetListResponse(items: [], totalCount: 0, limit: limit, offset: offset)
                    }
                    let filtered = self.presetManager.list(
                        query: query,
                        folder: folder,
                        favoritesOnly: favoritesOnly,
                        tag: tag,
                        playlistId: playlistId
                    )
                    let total = filtered.count
                    let start = min(max(0, offset), total)
                    let end = min(start + max(1, limit), total)
                    return PresetListResponse(
                        items: Array(filtered[start..<end]),
                        totalCount: total,
                        limit: limit,
                        offset: offset
                    )
                }
            },
            selectPreset: { [weak self] request in
                try await MainActor.run {
                    guard let self else {
                        throw ControlAPIError.serviceUnavailable("Controller unavailable.")
                    }
                    guard let preset = self.presetManager.preset(matching: request.presetId) else {
                        throw ControlAPIError.notFound("Preset '\(request.presetId)' not found.")
                    }
                    if preset.isQuarantined {
                        throw ControlAPIError.conflict("Preset '\(preset.title)' is quarantined: \(preset.quarantineReason ?? "failed to load")")
                    }
                    self.selectPreset(id: preset.id, transition: request.transition)
                    return self.currentSnapshot()
                }
            },
            nextPreset: { [weak self] transition in
                await MainActor.run {
                    guard let self else {
                        return AppStateSnapshot(
                            serverId: "unknown",
                            serverName: "AcidScope",
                            audio: AudioState(activeSource: ActiveAudioSource(type: .inputDevice, displayName: "Stopped"))
                        )
                    }
                    self.nextPreset(transition: transition)
                    return self.currentSnapshot()
                }
            },
            previousPreset: { [weak self] transition in
                await MainActor.run {
                    guard let self else {
                        return AppStateSnapshot(
                            serverId: "unknown",
                            serverName: "AcidScope",
                            audio: AudioState(activeSource: ActiveAudioSource(type: .inputDevice, displayName: "Stopped"))
                        )
                    }
                    self.previousPreset(transition: transition)
                    return self.currentSnapshot()
                }
            },
            randomPreset: { [weak self] request in
                try await MainActor.run {
                    guard let self else {
                        throw ControlAPIError.serviceUnavailable("Controller unavailable.")
                    }
                    let resolvedPlaylistId: String?
                    if let requestedPlaylistId = request.playlistId, !requestedPlaylistId.isEmpty {
                        guard let playlist = self.presetManager.playlist(matching: requestedPlaylistId) else {
                            throw ControlAPIError.notFound("Playlist '\(requestedPlaylistId)' not found.")
                        }
                        resolvedPlaylistId = playlist.id
                    } else {
                        resolvedPlaylistId = nil
                    }
                    guard let selected = self.presetManager.random(
                        favoritesOnly: request.favoritesOnly ?? false,
                        playlistId: resolvedPlaylistId,
                        tag: request.tag
                    ) else {
                        throw ControlAPIError.notFound("No matching presets found.")
                    }
                    let transition = request.transition ?? .soft
                    self.syncPresetLibraryState()
                    self.renderCoordinator?.loadPreset(at: selected.url.path, transition: transition)
                    self.triggerHUDToast()
                    self.broadcastPresetChanged(transition: transition)
                    return self.currentSnapshot()
                }
            },
            patchPreset: { [weak self] idOrSlug, request in
                try await MainActor.run {
                    guard let self else {
                        throw ControlAPIError.serviceUnavailable("Controller unavailable.")
                    }
                    guard let existing = self.presetManager.preset(matching: idOrSlug) else {
                        throw ControlAPIError.notFound("Preset '\(idOrSlug)' not found.")
                    }
                    if let tags = request.tags {
                        _ = self.presetManager.setTags(tags, for: existing.id)
                    }
                    if let isFavorite = request.isFavorite {
                        _ = self.presetManager.setFavorite(id: existing.id, isFavorite: isFavorite)
                    }
                    if let isQuarantined = request.isQuarantined {
                        if isQuarantined {
                            _ = self.presetManager.quarantine(pathOrId: existing.id, reason: "Quarantined via API")
                        } else {
                            _ = self.presetManager.unquarantine(id: existing.id)
                        }
                    }
                    self.syncPresetLibraryState()
                    guard let updated = self.presetManager.preset(matching: existing.id) else {
                        throw ControlAPIError.notFound("Preset '\(idOrSlug)' not found.")
                    }
                    if updated.id == self.currentPreset?.id {
                        self.broadcastWebSocketEvent(.stateSnapshot(self.currentSnapshot()))
                    }
                    return updated
                }
            },
            rescanPresets: { [weak self] in
                await MainActor.run {
                    guard let self else {
                        return PresetRescanResponse(totalCount: 0, addedCount: 0)
                    }
                    let response = self.presetManager.rescan()
                    self.syncPresetLibraryState()
                    return response
                }
            },
            listPlaylists: { [weak self] in
                await MainActor.run { self?.playlists ?? [] }
            },
            createPlaylist: { [weak self] request in
                try await MainActor.run {
                    guard let self else {
                        throw ControlAPIError.serviceUnavailable("Controller unavailable.")
                    }
                    let trimmed = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else {
                        throw ControlAPIError.badRequest("Playlist name must not be empty.")
                    }
                    let resolvedIds = request.presetIds.compactMap { self.presetManager.resolvePresetId($0) }
                    guard let created = self.createPlaylist(name: trimmed, presetIds: resolvedIds) else {
                        throw ControlAPIError.badRequest("Failed to create playlist.")
                    }
                    return created
                }
            },
            patchPlaylist: { [weak self] idOrSlug, request in
                try await MainActor.run {
                    guard let self else {
                        throw ControlAPIError.serviceUnavailable("Controller unavailable.")
                    }
                    guard let existing = self.presetManager.playlist(matching: idOrSlug) else {
                        throw ControlAPIError.notFound("Playlist '\(idOrSlug)' not found.")
                    }
                    if let name = request.name {
                        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else {
                            throw ControlAPIError.badRequest("Playlist name must not be empty.")
                        }
                        self.renamePlaylist(id: existing.id, name: trimmed)
                    }
                    if let presetIds = request.presetIds {
                        let resolvedIds = presetIds.compactMap { self.presetManager.resolvePresetId($0) }
                        self.setPlaylistPresets(playlistId: existing.id, presetIds: resolvedIds)
                    }
                    guard let updated = self.presetManager.playlist(id: existing.id) else {
                        throw ControlAPIError.notFound("Playlist '\(idOrSlug)' not found.")
                    }
                    return updated
                }
            },
            deletePlaylist: { [weak self] idOrSlug in
                try await MainActor.run {
                    guard let self else {
                        throw ControlAPIError.serviceUnavailable("Controller unavailable.")
                    }
                    guard let existing = self.presetManager.playlist(matching: idOrSlug) else {
                        throw ControlAPIError.notFound("Playlist '\(idOrSlug)' not found.")
                    }
                    self.deletePlaylist(id: existing.id)
                }
            },
            setActivePlaylist: { [weak self] request in
                try await MainActor.run {
                    guard let self else {
                        throw ControlAPIError.serviceUnavailable("Controller unavailable.")
                    }
                    if let requestedId = request.playlistId, !requestedId.isEmpty {
                        guard let playlist = self.presetManager.playlist(matching: requestedId) else {
                            throw ControlAPIError.notFound("Playlist '\(requestedId)' not found.")
                        }
                        self.activatePlaylist(id: playlist.id)
                    } else {
                        self.activatePlaylist(id: nil, loadIfNeeded: false)
                    }
                    return self.currentSnapshot()
                }
            },
            listTags: { [weak self] in
                await MainActor.run { self?.availableTags ?? [] }
            },
            patchPlayback: { [weak self] request in
                try await MainActor.run {
                    guard let self else {
                        throw ControlAPIError.serviceUnavailable("Controller unavailable.")
                    }
                    self.updatePlayback { p in
                        PlaybackState(
                            isPaused: request.isPaused ?? p.isPaused,
                            isPresetLocked: request.isPresetLocked ?? p.isPresetLocked,
                            isShuffled: request.isShuffled ?? p.isShuffled,
                            presetDurationSec: request.presetDurationSec.map { max(1.0, min($0, 3600.0)) } ?? p.presetDurationSec,
                            softCutDurationSec: request.softCutDurationSec.map { max(0.0, min($0, 30.0)) } ?? p.softCutDurationSec,
                            beatSensitivity: request.beatSensitivity.map { max(0.0, min($0, 5.0)) } ?? p.beatSensitivity,
                            hardCutEnabled: request.hardCutEnabled ?? p.hardCutEnabled,
                            hardCutSensitivity: request.hardCutSensitivity.map { max(0.1, min($0, 10.0)) } ?? p.hardCutSensitivity,
                            hardCutDurationSec: request.hardCutDurationSec.map { max(1.0, min($0, 600.0)) } ?? p.hardCutDurationSec,
                            meshWidth: request.meshWidth.map { max(8, min($0, 256)) } ?? p.meshWidth,
                            meshHeight: request.meshHeight.map { max(8, min($0, 256)) } ?? p.meshHeight
                        )
                    }
                    return self.playback
                }
            },
            listAudioSources: { [weak self] in
                await MainActor.run {
                    guard let self else {
                        return AudioSourcesResponse(
                            systemTapAvailable: false,
                            permissionStatus: .unavailable,
                            runningApps: [],
                            inputDevices: [],
                            ndiSources: []
                        )
                    }
                    self.refreshAudioDevices()
                    return self.currentAudioSourcesResponse()
                }
            },
            selectAudioSource: { [weak self] request in
                try await MainActor.run {
                    guard let self else {
                        throw ControlAPIError.serviceUnavailable("Controller unavailable.")
                    }
                    do {
                        let source: ActiveAudioSource
                        switch request.type {
                        case .systemTap:
                            source = try self.audioEngine.selectSystemTap()
                        case .appTap:
                            guard let identifier = request.identifier?.trimmingCharacters(in: .whitespacesAndNewlines),
                                  !identifier.isEmpty else {
                                throw ControlAPIError.badRequest("App tap requires an identifier (bundleId, PID, or app name).")
                            }
                            let matchedApp = self.runningAudioApps.first { app in
                                app.bundleId == identifier
                                    || String(app.pid) == identifier
                                    || app.name.caseInsensitiveCompare(identifier) == .orderedSame
                            }
                            let targetIdentifier = matchedApp.map { $0.bundleId ?? String($0.pid) } ?? identifier
                            source = try self.audioEngine.selectAppTap(
                                bundleIdOrPid: targetIdentifier,
                                displayName: matchedApp?.name
                            )
                        case .inputDevice:
                            source = try self.audioEngine.selectInputDevice(
                                uid: request.identifier,
                                channelOffset: request.channelOffset ?? 0
                            )
                        case .ndi:
                            guard let identifier = request.identifier?.trimmingCharacters(in: .whitespacesAndNewlines),
                                  !identifier.isEmpty else {
                                throw ControlAPIError.badRequest("NDI audio source requires a source name identifier.")
                            }
                            let urlAddress = self.ndiSources.first(where: { $0.name == identifier })?.urlAddress
                            source = try self.audioEngine.selectNDISource(
                                name: identifier,
                                urlAddress: urlAddress,
                                channelOffset: request.channelOffset ?? 0
                            )
                        }
                        self.activeAudioSource = source
                        if request.type == .systemTap || request.type == .appTap {
                            self.audioPermissionStatus = self.audioEngine.permissionStatus
                        }
                        if let sr = source.sampleRate {
                            self.renderCoordinator?.setAudioSampleRate(sr)
                        }
                        self.lastError = nil
                        self.persistAppSettings()
                        self.triggerHUDToast()
                        self.syncNDIHUDBurnIn()
                        self.broadcastWebSocketEvent(.audioUpdated(self.currentAudioState()))
                        return self.currentAudioState()
                    } catch let apiError as ControlAPIError {
                        throw apiError
                    } catch let tapError as ProcessTapError {
                        self.activeAudioSource = self.audioEngine.activeSource
                        self.audioPermissionStatus = self.audioEngine.permissionStatus
                        self.lastError = "Failed to tap app audio: \(tapError)"
                        if case .processNotFound(let id) = tapError {
                            throw ControlAPIError.notFound("Audio app '\(id)' not found.")
                        }
                        throw ControlAPIError.serviceUnavailable("Failed to tap app audio: \(tapError)")
                    } catch let inputError as CoreAudioInputError {
                        self.activeAudioSource = self.audioEngine.activeSource
                        self.audioPermissionStatus = self.audioEngine.permissionStatus
                        self.lastError = "Failed to start audio input: \(inputError)"
                        if case .deviceNotFound(let id) = inputError {
                            throw ControlAPIError.notFound("Audio input device '\(id)' not found.")
                        }
                        throw ControlAPIError.serviceUnavailable("Failed to start audio input: \(inputError)")
                    } catch {
                        self.activeAudioSource = self.audioEngine.activeSource
                        if request.type == .systemTap || request.type == .appTap {
                            self.audioPermissionStatus = self.audioEngine.permissionStatus
                        }
                        self.lastError = "Failed to switch audio source: \(error)"
                        throw ControlAPIError.serviceUnavailable("Failed to switch audio source: \(error)")
                    }
                }
            },
            patchAudioSettings: { [weak self] request in
                await MainActor.run {
                    guard let self else { return AudioSettings().asFallbackState() }
                    let current = self.audioSettings
                    self.updateAudioSettings(
                        AudioSettings(
                            gainDb: request.gainDb ?? current.gainDb,
                            agcEnabled: request.agcEnabled ?? current.agcEnabled,
                            isMuted: request.isMuted ?? current.isMuted,
                            bassSensitivity: request.bassSensitivity ?? current.bassSensitivity,
                            midSensitivity: request.midSensitivity ?? current.midSensitivity,
                            trebleSensitivity: request.trebleSensitivity ?? current.trebleSensitivity
                        )
                    )
                    return self.currentAudioState()
                }
            },
            listDisplays: { [weak self] in
                await MainActor.run {
                    self?.refreshDisplays()
                    return self?.displays ?? []
                }
            },
            patchLocalVideo: { [weak self] request in
                try await MainActor.run {
                    guard let self else {
                        throw ControlAPIError.serviceUnavailable("Controller unavailable.")
                    }
                    if let displayId = request.displayId, !displayId.isEmpty {
                        self.refreshDisplays()
                        guard self.displays.contains(where: { $0.displayId == displayId }) else {
                            throw ControlAPIError.notFound("Display '\(displayId)' not found.")
                        }
                    }
                    if let hudMode = request.hudMode {
                        self.setHUDMode(hudMode)
                    }
                    if let fps = request.fps {
                        self.setTargetFPS(max(1, min(fps, 120)))
                    }
                    let desiredEnabled = request.enabled ?? self.isVisualizerOpen
                    if desiredEnabled {
                        if request.mode != nil || request.displayId != nil {
                            self.setDisplayMode(
                                request.mode ?? self.localVideo.mode,
                                displayId: request.displayId ?? self.localVideo.displayId
                            )
                        } else if !self.isVisualizerOpen {
                            self.setVisualizerOpen(true)
                        }
                    } else {
                        self.localVideo = LocalVideoState(
                            enabled: false,
                            mode: request.mode ?? self.localVideo.mode,
                            displayId: request.displayId ?? self.localVideo.displayId,
                            hudMode: self.localVideo.hudMode,
                            fps: self.localVideo.fps
                        )
                        self.persistAppSettings()
                        if self.isVisualizerOpen {
                            self.setVisualizerOpen(false)
                        } else {
                            self.broadcastWebSocketEvent(.videoUpdated(VideoState(local: self.localVideo, ndi: self.ndiVideo)))
                        }
                    }
                    return self.localVideo
                }
            },
            patchNDIVideo: { [weak self] request in
                await MainActor.run {
                    guard let self else { return NDIVideoState() }
                    if request.width != nil || request.height != nil {
                        self.setNDIMatchCanvasResolution(false)
                    }
                    self.updateNDIVideo { current in
                        NDIVideoState(
                            enabled: request.enabled ?? current.enabled,
                            streamName: request.streamName ?? current.streamName,
                            groups: request.groups ?? current.groups,
                            width: request.width.map { max(320, min($0, 7680)) } ?? current.width,
                            height: request.height.map { max(180, min($0, 4320)) } ?? current.height,
                            fps: request.fps.map { max(1.0, min($0, 120.0)) } ?? current.fps,
                            pixelFormat: request.pixelFormat ?? current.pixelFormat,
                            includeAudio: request.includeAudio ?? current.includeAudio,
                            hudBurnIn: request.hudBurnIn ?? current.hudBurnIn,
                            pauseWhenNoReceivers: request.pauseWhenNoReceivers ?? current.pauseWhenNoReceivers,
                            receiverCount: current.receiverCount
                        )
                    }
                    return self.ndiVideo
                }
            },
            fetchSnapshotJPEG: { [weak self] width, quality in
                let encoder = await MainActor.run { self?.snapshotEncoder }
                return encoder?.encodeJPEG(width: width, quality: quality)
            }
        )
    }

    // MARK: - Internal Wiring

    private func wireCallbacks() {
        let hub = webSocketHub
        Task {
            await hub.setOnConnectionCountChanged { [weak self] count in
                Task { @MainActor [weak self] in
                    self?.activeWebSocketCount = count
                }
            }
        }

        audioEngine.onInputDevicesChanged = { [weak self] devices in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.audioDevices = devices
                self.broadcastWebSocketEvent(.audioSourcesChanged(self.currentAudioSourcesResponse()))
            }
        }

        audioEngine.onRunningAppsChanged = { [weak self] apps in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.runningAudioApps = apps
                self.broadcastWebSocketEvent(.audioSourcesChanged(self.currentAudioSourcesResponse()))
            }
        }

        audioEngine.onNDISourcesChanged = { [weak self] sources in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.ndiSources = sources
                self.broadcastWebSocketEvent(.audioSourcesChanged(self.currentAudioSourcesResponse()))
            }
        }

        audioEngine.onNDIConnectionStateChanged = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.activeAudioSource = self.audioEngine.activeSource
                self.syncNDIHUDBurnIn()
                self.broadcastWebSocketEvent(.audioUpdated(self.currentAudioState()))
            }
        }

        audioEngine.onPermissionStatusChanged = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.audioPermissionStatus = status
                self.broadcastWebSocketEvent(.audioUpdated(self.currentAudioState()))
            }
        }

        audioEngine.onTargetProcessExited = { [weak self] appName in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.activeAudioSource = self.audioEngine.activeSource
                self.audioPermissionStatus = self.audioEngine.permissionStatus
                self.lastError = "Tapped app exited (\(appName)). Audio capture stopped."
                self.triggerHUDToast()
                self.broadcastWebSocketEvent(.audioUpdated(self.currentAudioState()))
            }
        }

        audioEngine.onSampleRateChanged = { [weak self] sr in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.renderCoordinator?.setAudioSampleRate(sr)
                self.activeAudioSource = self.audioEngine.activeSource
                self.broadcastWebSocketEvent(.audioUpdated(self.currentAudioState()))
            }
        }

        audioEngine.onActiveInputDeviceDisconnected = { [weak self] deviceName in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.audioDevices = self.audioEngine.availableInputDevices()
                if let fallback = self.audioDevices.first(where: { $0.isDefault }) ?? self.audioDevices.first {
                    self.selectInputDevice(uid: fallback.uid, channelOffset: 0)
                    self.lastError = "Audio input disconnected (\(deviceName)). Switched to \(fallback.name)."
                } else {
                    self.activeAudioSource = self.audioEngine.activeSource
                    self.lastError = "Audio input disconnected (\(deviceName)). Audio capture stopped."
                    self.broadcastWebSocketEvent(.audioUpdated(self.currentAudioState()))
                }
                self.triggerHUDToast()
            }
        }

        presetManager.onLibraryChanged = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncPresetLibraryState()
            }
        }

        renderCoordinator?.onAudioLevels = { [weak self] levels in
            Task {
                await hub.publishAudioLevels(levels)
            }
            Task { @MainActor [weak self] in
                self?.audioLevels = levels
            }
        }

        renderCoordinator?.onMetrics = { [weak self] metrics in
            Task {
                await hub.publishMetrics(metrics)
            }
            Task { @MainActor [weak self] in
                self?.metrics = metrics
            }
        }

        renderCoordinator?.onPresetSwitchFailed = { [weak self] filename, message in
            Self.logger.error("Preset switch failed for '\(filename, privacy: .public)': \(message, privacy: .public)")
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.presetManager.quarantine(pathOrId: filename, reason: message)
                self.syncPresetLibraryState()
                self.nextPreset(transition: .hard)
            }
        }

        renderCoordinator?.onPresetSwitchRequested = { [weak self] isHardCut in
            Task { @MainActor [weak self] in
                guard let self, !self.playback.isPresetLocked else { return }
                self.nextPreset(transition: isHardCut ? .hard : .soft)
            }
        }

        renderCoordinator?.onError = { [weak self] msg in
            Task { @MainActor [weak self] in
                self?.lastError = msg
            }
        }

        if let ndiVideoSink {
            ndiVideoSink.updateScalingMode(aspectScalingMode)
            renderCoordinator?.onFramePublished = { [weak ndiVideoSink] in
                ndiVideoSink?.submitLatestFrame()
            }
            renderCoordinator?.onProcessedPCM = { [weak ndiVideoSink] samples, frameCount, sampleRate in
                ndiVideoSink?.submitProcessedAudio(
                    interleavedStereo: samples,
                    frameCount: frameCount,
                    sampleRate: sampleRate
                )
            }
            renderCoordinator?.ndiReceiverCountProvider = { [weak ndiVideoSink] in
                ndiVideoSink?.receiverCount ?? 0
            }
            ndiVideoSink.onConfigurationApplied = { [weak self] sourceName, rxCount in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.ndiActiveSourceName = self.ndiVideo.enabled ? sourceName : nil
                    let effectiveRX = self.ndiVideo.enabled ? rxCount : 0
                    if self.ndiVideo.receiverCount != effectiveRX {
                        self.ndiVideo = NDIVideoState(
                            enabled: self.ndiVideo.enabled,
                            streamName: self.ndiVideo.streamName,
                            groups: self.ndiVideo.groups,
                            width: self.ndiVideo.width,
                            height: self.ndiVideo.height,
                            fps: self.ndiVideo.fps,
                            pixelFormat: self.ndiVideo.pixelFormat,
                            includeAudio: self.ndiVideo.includeAudio,
                            hudBurnIn: self.ndiVideo.hudBurnIn,
                            pauseWhenNoReceivers: self.ndiVideo.pauseWhenNoReceivers,
                            receiverCount: effectiveRX
                        )
                        self.broadcastWebSocketEvent(.videoUpdated(VideoState(local: self.localVideo, ndi: self.ndiVideo)))
                    }
                }
            }
            ndiVideoSink.onReceiverCountChanged = { [weak self] count in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.ndiVideo = NDIVideoState(
                        enabled: self.ndiVideo.enabled,
                        streamName: self.ndiVideo.streamName,
                        groups: self.ndiVideo.groups,
                        width: self.ndiVideo.width,
                        height: self.ndiVideo.height,
                        fps: self.ndiVideo.fps,
                        pixelFormat: self.ndiVideo.pixelFormat,
                        includeAudio: self.ndiVideo.includeAudio,
                        hudBurnIn: self.ndiVideo.hudBurnIn,
                        pauseWhenNoReceivers: self.ndiVideo.pauseWhenNoReceivers,
                        receiverCount: count
                    )
                    self.metrics = RenderMetrics(
                        renderFps: self.metrics.renderFps,
                        gpuFrameMs: self.metrics.gpuFrameMs,
                        ndiReceiverCount: count,
                        droppedFrames: self.metrics.droppedFrames
                    )
                    self.updateRenderIdleState()
                    self.updateNDIActivityAssertion()
                    self.broadcastWebSocketEvent(.videoUpdated(VideoState(local: self.localVideo, ndi: self.ndiVideo)))
                }
            }
        }
    }

    private static func normalizedOptionalString(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func findBundledPresetsDirectory() -> URL? {
        if let resURL = Bundle.main.resourceURL?.appendingPathComponent("Presets", isDirectory: true),
           FileManager.default.fileExists(atPath: resURL.path) {
            return resURL
        }
        return nil
    }
}

private extension AudioSettings {
    func asFallbackState() -> AudioState {
        AudioState(
            activeSource: ActiveAudioSource(type: .inputDevice, displayName: "Stopped"),
            settings: self
        )
    }
}
