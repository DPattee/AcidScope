import AcidScopeAudio
import AcidScopePresets
import AcidScopeProtocol
import AcidScopeRender
import AppKit
import CoreGraphics
import Foundation
import Observation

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

/// Central `@MainActor @Observable` coordinator wiring audio capture, render thread,
/// preset library, display enumeration, and window/HUD state for `AcidScopeMac`.
@MainActor
@Observable
public final class AcidScopeAppController {
    public let audioEngine: AudioEngineManager
    public let surfacePool: IOSurfacePool?
    public let renderCoordinator: RenderCoordinator?
    public let presetManager: PresetManager
    public let displaySleepManager = DisplaySleepManager()

    private static let themeModeDefaultsKey = "AcidScope.uiThemeMode"
    private static let appearanceModeDefaultsKey = "AcidScope.uiAppearanceMode"

    // Observable UI state
    public var themeMode: UIThemeMode = .jazz {
        didSet {
            UserDefaults.standard.set(themeMode.rawValue, forKey: Self.themeModeDefaultsKey)
        }
    }
    public var appearanceMode: UIAppearanceMode = .dark {
        didSet {
            UserDefaults.standard.set(appearanceMode.rawValue, forKey: Self.appearanceModeDefaultsKey)
        }
    }
    public var playback = PlaybackState()
    public var presets: [PresetInfo] = []
    public var folders: [String] = []
    public var currentPreset: PresetInfo?
    public var audioDevices: [AudioInputDevice] = []
    public var runningAudioApps: [RunningAudioApp] = []
    public var audioPermissionStatus: AudioPermissionStatus = .unknown
    public var activeAudioSource: ActiveAudioSource = ActiveAudioSource(type: .inputDevice, displayName: "Stopped")
    public var audioSettings = AudioSettings()
    public var audioLevels = AudioLevels(rmsL: 0, rmsR: 0, peakL: 0, peakR: 0, bass: 0, mid: 0, treble: 0, isSilent: true)
    public var metrics = RenderMetrics()
    public var displays: [DisplayDescriptor] = []
    public var localVideo = LocalVideoState(enabled: false, mode: .windowed, hudMode: .auto, fps: 60)
    public var renderResolutionPreset: RenderResolutionPreset = .auto
    public private(set) var renderWidth: Int = 1280
    public private(set) var renderHeight: Int = 720
    public var aspectScalingMode: AspectScalingMode = .aspectFill
    public var isVisualizerOpen: Bool = false
    public private(set) var isControlPreviewVisible: Bool = false
    public private(set) var isVisualizerVisible: Bool = false
    public var isRenderIdle: Bool { !isControlPreviewVisible && !isVisualizerVisible }
    public var hudVisible: Bool = false
    public var lastError: String?
    public var presetToastID: Int = 0

    private var hudHideTask: Task<Void, Never>?
    private var resizeDebounceTask: Task<Void, Never>?
    private var lastVisualizerDrawableSize: CGSize = .zero
    private var lastVisualizerNativeDisplaySize: CGSize?
    private var hasBootstrapped = false

    public var onToggleVisualizerWindow: ((Bool) -> Void)?
    public var onApplyVisualizerMode: ((LocalDisplayMode, String?) -> Void)?

    public init() {
        if let savedThemeRaw = UserDefaults.standard.string(forKey: Self.themeModeDefaultsKey),
           let savedTheme = UIThemeMode(rawValue: savedThemeRaw) {
            self.themeMode = savedTheme
        }
        if let savedAppearanceRaw = UserDefaults.standard.string(forKey: Self.appearanceModeDefaultsKey),
           let savedAppearance = UIAppearanceMode(rawValue: savedAppearanceRaw) {
            self.appearanceMode = savedAppearance
        }

        self.audioEngine = AudioEngineManager()
        let bundledURL = Self.findBundledPresetsDirectory()
        self.presetManager = PresetManager(bundledFolder: bundledURL)
        let pool = IOSurfacePool()
        self.surfacePool = pool
        if let pool {
            self.renderCoordinator = RenderCoordinator(
                surfacePool: pool,
                ringBuffer: audioEngine.ringBuffer,
                audioRouter: audioEngine.router,
                width: 1280,
                height: 720,
                targetFPS: 60
            )
        } else {
            self.renderCoordinator = nil
        }

        wireCallbacks()
    }

    public func bootstrap() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        refreshDisplays()
        refreshAudioDevices()
        rescanPresets()

        if let renderCoordinator {
            do {
                try renderCoordinator.start()
                renderCoordinator.applyPlaybackState(playback)
                if let first = presetManager.next() {
                    currentPreset = first.info
                    renderCoordinator.loadPreset(at: first.url.path, transition: .hard)
                    triggerHUDToast()
                }
            } catch {
                lastError = "Render engine failed to start: \(error)"
            }
        } else {
            lastError = "No Metal device available."
        }

        // Start default input device if available
        if let defaultDevice = audioDevices.first(where: { $0.isDefault }) ?? audioDevices.first {
            selectInputDevice(uid: defaultDevice.uid, channelOffset: 0)
        }

        updateDisplaySleepAssertion()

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
        resizeDebounceTask?.cancel()
        resizeDebounceTask = nil
        audioEngine.stopAll()
        renderCoordinator?.stop()
        displaySleepManager.allowSleep()
    }

    // MARK: - Presets

    public func rescanPresets() {
        _ = presetManager.rescan()
        presets = presetManager.list()
        folders = presetManager.folders()
        currentPreset = presetManager.currentPreset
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
                presets = presetManager.list()
                folders = presetManager.folders()
            } catch {
                lastError = "Failed to add folder: \(error)"
            }
        }
    }

    public func selectPreset(id: String, transition: TransitionType = .soft) {
        guard let selected = presetManager.select(id: id) else { return }
        currentPreset = selected.info
        presets = presetManager.list()
        renderCoordinator?.loadPreset(at: selected.url.path, transition: transition)
        triggerHUDToast()
    }

    public func nextPreset(transition: TransitionType = .soft) {
        guard let selected = presetManager.next() else { return }
        currentPreset = selected.info
        presets = presetManager.list()
        renderCoordinator?.loadPreset(at: selected.url.path, transition: transition)
        triggerHUDToast()
    }

    public func previousPreset(transition: TransitionType = .soft) {
        guard let selected = presetManager.previous() else { return }
        currentPreset = selected.info
        presets = presetManager.list()
        renderCoordinator?.loadPreset(at: selected.url.path, transition: transition)
        triggerHUDToast()
    }

    public func randomPreset(favoritesOnly: Bool = false, transition: TransitionType = .soft) {
        guard let selected = presetManager.random(favoritesOnly: favoritesOnly) else { return }
        currentPreset = selected.info
        presets = presetManager.list()
        renderCoordinator?.loadPreset(at: selected.url.path, transition: transition)
        triggerHUDToast()
    }

    public func toggleFavorite(id: String? = nil) {
        guard let targetId = id ?? currentPreset?.id,
              let updated = presetManager.toggleFavorite(id: targetId) else { return }
        if currentPreset?.id == updated.id {
            currentPreset = updated
        }
        presets = presetManager.list()
    }

    public func unquarantinePreset(id: String) {
        _ = presetManager.unquarantine(id: id)
        presets = presetManager.list()
    }

    // MARK: - Playback

    public func updatePlayback(_ transform: (PlaybackState) -> PlaybackState) {
        let updated = transform(playback)
        playback = updated
        presetManager.isShuffled = updated.isShuffled
        renderCoordinator?.applyPlaybackState(updated)
        updateDisplaySleepAssertion()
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
                meshWidth: p.meshWidth,
                meshHeight: p.meshHeight
            )
        }
    }

    // MARK: - Audio

    public func refreshAudioDevices() {
        audioDevices = audioEngine.availableInputDevices()
        runningAudioApps = audioEngine.availableRunningApps()
    }

    public func refreshAudioSources() {
        refreshAudioDevices()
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
            triggerHUDToast()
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
            triggerHUDToast()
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
        } catch {
            activeAudioSource = audioEngine.activeSource
            audioPermissionStatus = audioEngine.permissionStatus
            lastError = "Failed to start audio input: \(error)"
        }
    }

    public func updateAudioSettings(_ settings: AudioSettings) {
        let clamped = AudioSettings(
            gainDb: min(max(settings.gainDb, -24.0), 24.0),
            agcEnabled: settings.agcEnabled,
            isMuted: settings.isMuted
        )
        audioSettings = clamped
        audioEngine.updateSettings(clamped)
    }

    public func toggleMute() {
        updateAudioSettings(
            AudioSettings(
                gainDb: audioSettings.gainDb,
                agcEnabled: audioSettings.agcEnabled,
                isMuted: !audioSettings.isMuted
            )
        )
        triggerHUDToast()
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
        if localVideo.displayId == nil, let main = result.first(where: { $0.isMain }) ?? result.first {
            localVideo = LocalVideoState(
                enabled: localVideo.enabled,
                mode: localVideo.mode,
                displayId: main.displayId,
                hudMode: localVideo.hudMode,
                fps: localVideo.fps
            )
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
        if !open {
            isVisualizerVisible = false
            renderCoordinator?.setDisplaySyncActive(false)
            applyResolvedRenderSize(immediate: true)
            updateRenderIdleState()
        }
        updateDisplaySleepAssertion()
        onToggleVisualizerWindow?(open)
    }

    public func setControlPreviewVisible(_ visible: Bool) {
        guard isControlPreviewVisible != visible else { return }
        isControlPreviewVisible = visible
        updateRenderIdleState()
    }

    public func setVisualizerVisible(_ visible: Bool) {
        guard isVisualizerVisible != visible else { return }
        isVisualizerVisible = visible
        updateRenderIdleState()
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
        if mode == .fullscreen || mode == .borderlessFullscreen,
           let target = screen(for: targetDisplay) {
            let scale = target.backingScaleFactor
            lastVisualizerDrawableSize = CGSize(
                width: target.frame.width * scale,
                height: target.frame.height * scale
            )
            lastVisualizerNativeDisplaySize = RenderResolutionResolver.nativePixelSize(for: target)
            applyResolvedRenderSize(immediate: true)
        }
        if !isVisualizerOpen {
            isVisualizerOpen = true
            onToggleVisualizerWindow?(true)
        }
        updateDisplaySleepAssertion()
        onApplyVisualizerMode?(mode, targetDisplay)
    }

    public func setRenderResolutionPreset(_ preset: RenderResolutionPreset) {
        renderResolutionPreset = preset
        applyResolvedRenderSize(immediate: true)
    }

    public func updateVisualizerViewport(drawableSize: CGSize, screen: NSScreen?, immediate: Bool = false) {
        lastVisualizerDrawableSize = drawableSize
        lastVisualizerNativeDisplaySize = screen.flatMap { RenderResolutionResolver.nativePixelSize(for: $0) }
        applyResolvedRenderSize(immediate: immediate)
    }

    public func setVisualizerDisplaySyncActive(_ active: Bool) {
        renderCoordinator?.setDisplaySyncActive(active)
    }

    public func notifyVisualizerDidPresentFrame() {
        renderCoordinator?.notifyDisplayVSync()
    }

    private func applyResolvedRenderSize(immediate: Bool) {
        let resolved = RenderResolutionResolver.resolve(
            preset: renderResolutionPreset,
            isVisualizerOpen: isVisualizerOpen,
            drawableSize: lastVisualizerDrawableSize,
            nativeDisplaySize: lastVisualizerNativeDisplaySize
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
        } else {
            resizeDebounceTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self else { return }
                let latest = RenderResolutionResolver.resolve(
                    preset: self.renderResolutionPreset,
                    isVisualizerOpen: self.isVisualizerOpen,
                    drawableSize: self.lastVisualizerDrawableSize,
                    nativeDisplaySize: self.lastVisualizerNativeDisplaySize
                )
                guard latest.width != self.renderWidth || latest.height != self.renderHeight else { return }
                self.renderWidth = latest.width
                self.renderHeight = latest.height
                self.renderCoordinator?.resize(width: latest.width, height: latest.height)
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
        applyHUDVisibility()
    }

    public func setHUDMode(_ mode: HUDMode) {
        localVideo = LocalVideoState(
            enabled: localVideo.enabled,
            mode: localVideo.mode,
            displayId: localVideo.displayId,
            hudMode: mode,
            fps: localVideo.fps
        )
        applyHUDVisibility()
    }

    public func setTargetFPS(_ fps: Int) {
        localVideo = LocalVideoState(
            enabled: localVideo.enabled,
            mode: localVideo.mode,
            displayId: localVideo.displayId,
            hudMode: localVideo.hudMode,
            fps: fps
        )
        renderCoordinator?.setTargetFPS(fps)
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
    }

    private func applyHUDVisibility() {
        hudHideTask?.cancel()
        switch localVideo.hudMode {
        case .always:
            hudVisible = true
        case .off:
            hudVisible = false
        case .auto:
            hudVisible = true
            hudHideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                if self?.localVideo.hudMode == .auto {
                    self?.hudVisible = false
                }
            }
        }
    }

    // MARK: - Internal Wiring

    private func wireCallbacks() {
        audioEngine.onInputDevicesChanged = { [weak self] devices in
            Task { @MainActor [weak self] in
                self?.audioDevices = devices
            }
        }

        audioEngine.onRunningAppsChanged = { [weak self] apps in
            Task { @MainActor [weak self] in
                self?.runningAudioApps = apps
            }
        }

        audioEngine.onPermissionStatusChanged = { [weak self] status in
            Task { @MainActor [weak self] in
                self?.audioPermissionStatus = status
            }
        }

        audioEngine.onTargetProcessExited = { [weak self] appName in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.activeAudioSource = self.audioEngine.activeSource
                self.audioPermissionStatus = self.audioEngine.permissionStatus
                self.lastError = "Tapped app exited (\(appName)). Audio capture stopped."
                self.triggerHUDToast()
            }
        }

        audioEngine.onSampleRateChanged = { [weak self] sr in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.renderCoordinator?.setAudioSampleRate(sr)
                self.activeAudioSource = self.audioEngine.activeSource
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
                }
                self.triggerHUDToast()
            }
        }

        presetManager.onLibraryChanged = { [weak self] items in
            Task { @MainActor [weak self] in
                self?.presets = items
                self?.folders = self?.presetManager.folders() ?? []
            }
        }

        renderCoordinator?.onAudioLevels = { [weak self] levels in
            Task { @MainActor [weak self] in
                self?.audioLevels = levels
            }
        }

        renderCoordinator?.onMetrics = { [weak self] metrics in
            Task { @MainActor [weak self] in
                self?.metrics = metrics
            }
        }

        renderCoordinator?.onPresetSwitchFailed = { [weak self] filename, message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.presetManager.quarantine(pathOrId: filename, reason: message)
                self.presets = self.presetManager.list()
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
    }

    private static func findBundledPresetsDirectory() -> URL? {
        if let resURL = Bundle.main.resourceURL?.appendingPathComponent("Presets", isDirectory: true),
           FileManager.default.fileExists(atPath: resURL.path) {
            return resURL
        }
        return nil
    }
}
