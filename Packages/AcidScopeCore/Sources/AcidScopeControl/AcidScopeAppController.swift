import AcidScopeAudio
import AcidScopePresets
import AcidScopeProtocol
import AcidScopeRender
import AppKit
import Foundation
import Observation
import OSLog

/// Central `@MainActor @Observable` coordinator wiring audio capture, render thread,
/// preset library, display enumeration, NDI I/O, and the Control Plane for `AcidScopeMac`.
///
/// High-frequency telemetry (`audioLevels` at 15 Hz, `metrics` at 1 Hz) is isolated inside
/// `telemetry: TelemetryStore` so SwiftUI views observing `AcidScopeAppController` never
/// re-evaluate on audio meter ticks unless they explicitly subscribe to `controller.telemetry`.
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
    public let telemetry = TelemetryStore()
    public let serverId: String
    public let authManager: AuthManager
    public let authProvider: any ControlAuthProvider
    public let webSocketHub: WebSocketHub
    public let bonjourAdvertiser = BonjourAdvertiser()
    public let tokenStore: any LocalAuthTokenStore
    public let appGroupBridge: AppGroupBridge
    public private(set) var controlAPIServer: ControlAPIServer?

    let settingsStore: AppSettingsStore
    let eventBroadcaster: WebSocketEventBroadcaster
    let autoStartControlServer: Bool
    let launchAtLoginProvider: any LaunchAtLoginProvider
    let softwareUpdaterProvider: any SoftwareUpdaterProvider

    var screenParametersObserver: NSObjectProtocol?
    var didBecomeActiveObserver: NSObjectProtocol?
    var isRestoringSettings = false
    var savedAudioSource: (type: AudioSourceType, identifier: String?, displayName: String?, channelOffset: Int)?
    var visualizerDisplaySyncRequested = false
    var lastBroadcastPlaylists: [PresetPlaylist] = []
    var lastAppliedLibraryGeneration: Int = -1
    var hudHideTask: Task<Void, Never>?
    var ndiHUDToastVisible: Bool = false
    var ndiHUDHideTask: Task<Void, Never>?
    var resizeDebounceTask: Task<Void, Never>?
    var controlServerTask: Task<Void, Never>?
    var controlServerStartGeneration: UInt64 = 0
    var widgetThumbnailCaptureTask: Task<Void, Never>?
    var widgetPeriodicThumbnailTask: Task<Void, Never>?
    var cachedWidgetFavorites: [WidgetFavoritePreset] = []
    var lastSyncedWidgetState: WidgetSharedState?
    var lastVisualizerDrawableSize: CGSize = .zero
    var lastVisualizerNativeDisplaySize: CGSize?
    var hasBootstrapped = false

    nonisolated static let logger = Logger(subsystem: "com.acidscope.mac", category: "controller")

    // MARK: - Observable UI State

    public var themeMode: UIThemeMode = .jazz {
        didSet {
            guard !isRestoringSettings else { return }
            settingsStore.saveThemeMode(themeMode)
            syncWidgetState()
        }
    }

    public var appearanceMode: UIAppearanceMode = .dark {
        didSet {
            guard !isRestoringSettings else { return }
            settingsStore.saveAppearanceMode(appearanceMode)
            syncWidgetState()
        }
    }

    public var playback = PlaybackState()
    public var presets: [PresetInfo] = []
    public internal(set) var presetCount: Int = 0
    public internal(set) var favoritesCount: Int = 0
    public var folders: [String] = []
    public var folderSummaries: [PresetFolderInfo] = []
    public var userPresetFolders: [URL] = []
    public var userPresetFolderInfos: [PresetUserFolderInfo] = []
    public var playlists: [PresetPlaylist] = []
    public internal(set) var playlistPlayableCounts: [String: Int] = [:]
    public var activePlaylistId: String?
    public var availableTags: [TagSummary] = []
    public internal(set) var libraryRevision: Int = 0
    public internal(set) var isRescanningPresets: Bool = false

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
    public var activeAudioSource: ActiveAudioSource = .stopped
    public var audioSettings = AudioSettings()

    /// Forwarding accessors to `telemetry` (kept for backward compatibility with existing callers/tests;
    /// UI leaf views should read `controller.telemetry.audioLevels` / `controller.telemetry.metrics`).
    public var audioLevels: AudioLevels {
        get { telemetry.audioLevels }
        set { telemetry.audioLevels = newValue }
    }

    public var metrics: RenderMetrics {
        get { telemetry.metrics }
        set { telemetry.metrics = newValue }
    }

    public var displays: [DisplayDescriptor] = []
    public var localVideo = LocalVideoState(enabled: false, mode: .windowed, hudMode: .auto, fps: 60)
    public var ndiVideo = NDIVideoState()
    public var ndiMatchCanvasResolution: Bool = false
    public internal(set) var ndiActiveSourceName: String?

    public var isNDIStreamingActive: Bool {
        ndiVideo.enabled && (!ndiVideo.pauseWhenNoReceivers || ndiVideo.receiverCount > 0)
    }

    public var ndiEstimatedBandwidthMbps: Double {
        NDIVideoSendSink.estimatedBandwidthMbps(for: ndiVideo)
    }

    public var renderResolutionPreset: RenderResolutionPreset = .auto
    public internal(set) var renderWidth: Int = 1280
    public internal(set) var renderHeight: Int = 720

    public var aspectScalingMode: AspectScalingMode = .aspectFill {
        didSet {
            ndiVideoSink?.updateScalingMode(aspectScalingMode)
            guard !isRestoringSettings else { return }
            persistAppSettings()
        }
    }

    public var isVisualizerOpen: Bool = false
    public internal(set) var isControlPreviewVisible: Bool = false
    public internal(set) var isVisualizerVisible: Bool = false
    public internal(set) var visualizerScreenMaxFPS: Int?

    public var isRenderIdle: Bool {
        !isControlPreviewVisible && !isVisualizerVisible && !isNDIStreamingActive
    }

    public var effectiveLocalDisplayFPS: Double {
        FramePacingPolicy.effectiveLocalDisplayFPS(
            requestedFPS: localVideo.fps,
            screenMaximumFPS: visualizerScreenMaxFPS
        )
    }

    public var shouldUseDisplaySync: Bool {
        FramePacingPolicy.shouldUseDisplaySync(
            visualizerVisible: isVisualizerVisible,
            localEffectiveFPS: effectiveLocalDisplayFPS,
            ndiEnabled: ndiVideo.enabled,
            ndiFPS: ndiVideo.fps
        )
    }

    public var hudVisible: Bool = false
    public var hudDurationSec: Double = 4.0
    public var lastError: String?
    public var presetToastID: Int = 0

    // Remote control observable state
    public var remoteControlSettings = RemoteControlSettings()
    public internal(set) var isControlServerRunning: Bool = false
    public internal(set) var controlServerBoundPort: UInt16?
    public internal(set) var controlServerError: String?
    public internal(set) var isBonjourAdvertising: Bool = false
    public internal(set) var bonjourRegisteredName: String?
    public internal(set) var bonjourError: String?
    public internal(set) var pairedClients: [ClientInfo] = []
    public internal(set) var activePairingSession: PairingSession?
    public internal(set) var activeWebSocketCount: Int = 0
    public internal(set) var cachedPrimaryLANIPv4: String = "127.0.0.1"

    public var localTokenPath: String {
        if let fileStore = tokenStore as? FileLocalAuthTokenStore {
            return fileStore.localTokenURL.path
        }
        return "~/.config/acidscope/local.token"
    }

    // Launch at Login (SMAppService.mainApp)
    public internal(set) var launchAtLoginStatus: LaunchAtLoginStatus = .notRegistered
    public internal(set) var launchAtLoginError: String?
    public var isLaunchAtLoginEnabled: Bool {
        launchAtLoginStatus.isEnabled
    }

    // Software Updates (Sparkle 2 on Profile A direct-distribution builds)
    public internal(set) var softwareUpdaterState: SoftwareUpdaterState
    public var isSoftwareUpdaterAvailable: Bool {
        softwareUpdaterState.isAvailable
    }
    public var canCheckForUpdates: Bool {
        softwareUpdaterState.canCheckForUpdates
    }
    public var automaticallyChecksForUpdates: Bool {
        softwareUpdaterState.automaticallyChecksForUpdates
    }
    public var automaticallyDownloadsUpdates: Bool {
        softwareUpdaterState.automaticallyDownloadsUpdates
    }
    public var lastUpdateCheckDate: Date? {
        softwareUpdaterState.lastUpdateCheckDate
    }
    public var softwareUpdaterError: String? {
        softwareUpdaterState.statusError
    }

    public var apiDisplayHost: String {
        remoteControlSettings.localhostOnly ? "127.0.0.1" : cachedPrimaryLANIPv4
    }

    public var apiDisplayURL: String {
        let port = controlServerBoundPort ?? remoteControlSettings.port
        return "http://\(apiDisplayHost):\(port)"
    }

    public var onToggleVisualizerWindow: ((Bool) -> Void)?
    public var onApplyVisualizerMode: ((LocalDisplayMode, String?) -> Void)?

    // MARK: - Initialization

    public init(
        userDefaults: UserDefaults = .standard,
        presetStoreURL: URL = PresetStore.defaultStoreURL(),
        autoStartControlServer: Bool = true,
        authStorageURL: URL? = nil,
        tokenStore: (any LocalAuthTokenStore)? = nil,
        launchAtLoginProvider: any LaunchAtLoginProvider = SystemLaunchAtLoginProvider(),
        softwareUpdaterProvider: any SoftwareUpdaterProvider = NoOpSoftwareUpdaterProvider(),
        appGroupDirectory: URL? = nil,
        widgetTimelineReloader: (any WidgetTimelineReloader)? = nil,
        widgetReloadMinInterval: TimeInterval = 5.0
    ) {
        let settingsStore = AppSettingsStore(userDefaults: userDefaults)
        self.settingsStore = settingsStore
        self.autoStartControlServer = autoStartControlServer
        let isAppBundle = Bundle.main.bundlePath.hasSuffix(".app")
        let resolvedTokenStore = tokenStore ?? FileLocalAuthTokenStore()
        self.tokenStore = resolvedTokenStore
        let resolvedAppGroupDirectory = appGroupDirectory
            ?? (resolvedTokenStore as? FileLocalAuthTokenStore)?.appGroupDirectory
            ?? (isAppBundle ? AcidScopeAppGroupConstants.defaultContainerURL() : nil)
        let resolvedWidgetReloader: any WidgetTimelineReloader = widgetTimelineReloader
            ?? (isAppBundle
                ? SystemWidgetTimelineReloader()
                : NoOpWidgetTimelineReloader())
        self.appGroupBridge = AppGroupBridge(
            containerURL: resolvedAppGroupDirectory,
            reloader: resolvedWidgetReloader,
            reloadMinInterval: widgetReloadMinInterval
        )
        self.launchAtLoginProvider = launchAtLoginProvider
        self.launchAtLoginStatus = launchAtLoginProvider.status()
        self.softwareUpdaterProvider = softwareUpdaterProvider
        self.softwareUpdaterState = softwareUpdaterProvider.state
        self.isRestoringSettings = true

        let resolvedServerId = settingsStore.loadOrCreateServerId()
        self.serverId = resolvedServerId
        self.themeMode = settingsStore.loadThemeMode()
        self.appearanceMode = settingsStore.loadAppearanceMode()

        self.audioEngine = AudioEngineManager()
        let bundledURL = Self.findBundledPresetsDirectory()
        self.presetManager = PresetManager(
            bundledFolder: bundledURL,
            storeURL: presetStoreURL,
            asyncPersistence: true
        )
        let initialFolderSummaries = self.presetManager.folderSummaries()
        self.folderSummaries = initialFolderSummaries
        self.folders = initialFolderSummaries.map(\.path)
        self.userPresetFolders = self.presetManager.userFolders
        self.userPresetFolderInfos = self.presetManager.userFolderInfos()
        self.playlists = self.presetManager.playlists
        self.lastBroadcastPlaylists = self.presetManager.playlists
        self.activePlaylistId = self.presetManager.activePlaylistId
        self.availableTags = self.presetManager.allTags()

        var initialFPS = 60
        var initialServerName = RemoteControlSettings.defaultServerName()
        if let saved = settingsStore.loadAppSettings() {
            var restoredPlayback = saved.playback.clamped()
            restoredPlayback.isPaused = false
            self.playback = restoredPlayback
            self.presetManager.isShuffled = restoredPlayback.isShuffled

            let restoredAudioSettings = AudioSettings(
                gainDb: saved.audioSettings.gainDb.isFinite ? saved.audioSettings.gainDb : 0.0,
                agcEnabled: saved.audioSettings.agcEnabled,
                isMuted: saved.audioSettings.isMuted,
                bassSensitivity: saved.audioSettings.bassSensitivity.isFinite ? saved.audioSettings.bassSensitivity : 1.0,
                midSensitivity: saved.audioSettings.midSensitivity.isFinite ? saved.audioSettings.midSensitivity : 1.0,
                trebleSensitivity: saved.audioSettings.trebleSensitivity.isFinite ? saved.audioSettings.trebleSensitivity : 1.0
            ).clamped()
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
            var restoredNDI = saved.ndiVideo.clamped()
            restoredNDI.receiverCount = 0
            self.ndiVideo = restoredNDI
            self.ndiMatchCanvasResolution = saved.ndiMatchCanvasResolution
            self.remoteControlSettings = saved.remoteControl
            initialServerName = saved.remoteControl.serverName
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

        let resolvedAuthManager = AuthManager(
            serverId: resolvedServerId,
            serverName: initialServerName,
            storageURL: authStorageURL
        )
        self.authManager = resolvedAuthManager
        self.authProvider = resolvedAuthManager
        let hub = WebSocketHub()
        self.webSocketHub = hub
        self.eventBroadcaster = WebSocketEventBroadcaster(hub: hub)

        self.isRestoringSettings = false
        self.controlAPIServer = ControlAPIServer(
            authProvider: resolvedAuthManager,
            webSocketHub: hub,
            handlers: self.makeControlAPIHandlers()
        )
        self.softwareUpdaterProvider.onStateChanged = { [weak self] updated in
            self?.softwareUpdaterState = updated
        }
        wireCallbacks()
    }

    // MARK: - Lifecycle

    public func bootstrap() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        refreshDisplays()
        refreshAudioDevices()
        refreshPrimaryLANIPv4()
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
                    syncPlaylistState()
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

        restoreAudioSource()

        ndiVideoSink?.updateScalingMode(aspectScalingMode)
        if ndiVideo.enabled {
            applyNDIVideoConfiguration()
        }
        syncNDIHUDBurnIn()
        updateNDIActivityAssertion()
        updateDisplaySleepAssertion()

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.pairedClients = await self.authManager.listClients()
            if self.autoStartControlServer && self.remoteControlSettings.enabled {
                await self.startControlServerAsync()
            }
        }

        refreshLaunchAtLoginStatus()
        softwareUpdaterProvider.start()
        softwareUpdaterState = softwareUpdaterProvider.state
        startWidgetCommandWatcher()
        syncWidgetState(forceReload: true, scheduleThumbnail: true)
        startWidgetPeriodicThumbnailLoop()

        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshDisplays()
            }
        }

        didBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshLaunchAtLoginStatus()
                self?.refreshPrimaryLANIPv4()
            }
        }
    }

    public func shutdown() {
        if let observer = screenParametersObserver {
            NotificationCenter.default.removeObserver(observer)
            screenParametersObserver = nil
        }
        if let observer = didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            didBecomeActiveObserver = nil
        }
        softwareUpdaterProvider.onStateChanged = nil
        hudHideTask?.cancel()
        ndiHUDHideTask?.cancel()
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        widgetThumbnailCaptureTask?.cancel()
        widgetThumbnailCaptureTask = nil
        widgetPeriodicThumbnailTask?.cancel()
        widgetPeriodicThumbnailTask = nil
        appGroupBridge.stopWatchingCommands()
        controlServerStartGeneration &+= 1
        controlServerTask?.cancel()
        controlServerTask = nil
        bonjourAdvertiser.stop()
        eventBroadcaster.stop()
        let server = controlAPIServer
        Task {
            await server?.stop()
        }
        isControlServerRunning = false
        controlServerBoundPort = nil
        lastSyncedWidgetState = nil
        appGroupBridge.markHostStopped(state: currentWidgetSharedState(isRunning: false))
        ndiVideoSink?.stop()
        displaySleepManager.releaseAll()
        audioEngine.stopNDIDiscovery()
        audioEngine.stopAll()
        renderCoordinator?.stop()
        presetManager.flushPersistence()
    }

    // MARK: - Persistence

    func persistAppSettings() {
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
        var persistedNDI = ndiVideo
        persistedNDI.receiverCount = 0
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
            ndiVideo: persistedNDI,
            ndiMatchCanvasResolution: ndiMatchCanvasResolution,
            remoteControl: remoteControlSettings
        )
        settingsStore.saveAppSettings(payload)
    }

    // MARK: - Internal Wiring

    private func wireCallbacks() {
        bonjourAdvertiser.onStateChanged = { [weak self] advertising, name, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isBonjourAdvertising = advertising
                self.bonjourRegisteredName = name
                self.bonjourError = error
            }
        }

        let hub = webSocketHub
        let auth = authManager
        Task { [weak self] in
            await auth.setCallbacks(
                onClientsChanged: { [weak self] clients in
                    Task { @MainActor [weak self] in
                        self?.pairedClients = clients
                    }
                },
                onPairingSessionChanged: { [weak self] session in
                    Task { @MainActor [weak self] in
                        self?.activePairingSession = session
                    }
                },
                onClientRevoked: { clientId in
                    Task {
                        await hub.disconnectClients(withClientId: clientId)
                    }
                }
            )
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
                self.syncWidgetState()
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
                self.syncWidgetState()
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
                    self.syncWidgetState()
                    self.broadcastWebSocketEvent(.audioUpdated(self.currentAudioState()))
                }
                self.triggerHUDToast()
            }
        }

        // Single-copy snapshot delivery from FSEvents / folder add-remove.
        presetManager.onLibrarySnapshotChanged = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.applyLibrarySnapshot(snapshot)
            }
        }

        let telemetryStore = telemetry
        renderCoordinator?.onAudioLevels = { levels in
            if hub.hasAudioLevelsSubscribers {
                Task { await hub.publishAudioLevels(levels) }
            }
            Task { @MainActor in
                telemetryStore.audioLevels = levels
            }
        }

        renderCoordinator?.onMetrics = { metrics in
            if hub.hasMetricsSubscribers {
                Task { await hub.publishMetrics(metrics) }
            }
            Task { @MainActor in
                telemetryStore.metrics = metrics
            }
        }

        renderCoordinator?.onPresetSwitchFailed = { [weak self] filename, message in
            Self.logger.error("Preset switch failed for '\(filename, privacy: .public)': \(message, privacy: .public)")
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let updated = self.presetManager.quarantine(pathOrId: filename, reason: message) {
                    self.syncSinglePresetMutation(updated, tagsChanged: false, quarantineChanged: true)
                }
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
                        self.ndiVideo.receiverCount = effectiveRX
                        self.syncWidgetState()
                        self.broadcastWebSocketEvent(.videoUpdated(VideoState(local: self.localVideo, ndi: self.ndiVideo)))
                    }
                }
            }
            ndiVideoSink.onReceiverCountChanged = { [weak self] count in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.ndiVideo.receiverCount = count
                    self.telemetry.metrics = RenderMetrics(
                        renderFps: self.telemetry.metrics.renderFps,
                        gpuFrameMs: self.telemetry.metrics.gpuFrameMs,
                        ndiReceiverCount: count,
                        droppedFrames: self.telemetry.metrics.droppedFrames
                    )
                    self.updateRenderIdleState()
                    self.updateNDIActivityAssertion()
                    self.syncWidgetState(scheduleThumbnail: self.isNDIStreamingActive)
                    self.broadcastWebSocketEvent(.videoUpdated(VideoState(local: self.localVideo, ndi: self.ndiVideo)))
                }
            }
        }
    }

    static func normalizedOptionalString(_ value: String?) -> String? {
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
