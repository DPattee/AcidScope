import AcidScopeAudio
import AcidScopeProtocol
import AcidScopeRender
import AppKit
import CoreGraphics
import Foundation

// MARK: - Audio, Video, Displays & HUD

extension AcidScopeAppController {
    // MARK: - Audio

    func restoreAudioSource() {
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
    }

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
            syncWidgetState()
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
            syncWidgetState()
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
            syncWidgetState()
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
            syncWidgetState()
            broadcastWebSocketEvent(.audioUpdated(currentAudioState()))
        } catch {
            activeAudioSource = audioEngine.activeSource
            audioPermissionStatus = audioEngine.permissionStatus
            lastError = "Failed to start audio input: \(error)"
        }
    }

    public func updateAudioSettings(_ settings: AudioSettings) {
        let clamped = AudioSettings(
            gainDb: settings.gainDb.isFinite ? settings.gainDb : 0.0,
            agcEnabled: settings.agcEnabled,
            isMuted: settings.isMuted,
            bassSensitivity: settings.bassSensitivity.isFinite ? settings.bassSensitivity : 1.0,
            midSensitivity: settings.midSensitivity.isFinite ? settings.midSensitivity : 1.0,
            trebleSensitivity: settings.trebleSensitivity.isFinite ? settings.trebleSensitivity : 1.0
        ).clamped()
        let muteChanged = (audioSettings.isMuted != clamped.isMuted)
        audioSettings = clamped
        audioEngine.updateSettings(clamped)
        persistAppSettings()
        if muteChanged {
            triggerHUDToast()
        }
        syncWidgetState()
        broadcastWebSocketEvent(.audioUpdated(currentAudioState()))
    }

    public func mutateAudioSettings(_ mutate: (inout AudioSettings) -> Void) {
        var copy = audioSettings
        mutate(&copy)
        updateAudioSettings(copy)
    }

    public func updateAudioSettings(_ transform: (AudioSettings) -> AudioSettings) {
        updateAudioSettings(transform(audioSettings))
    }

    public func toggleMute() {
        mutateAudioSettings { $0.isMuted.toggle() }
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
            localVideo.displayId = main.displayId
        }
        if isVisualizerOpen {
            setVisualizerScreenMaxFPS(screen(for: localVideo.displayId)?.maximumFramesPerSecond)
        }
    }

    public func setVisualizerOpen(_ open: Bool) {
        isVisualizerOpen = open
        localVideo.enabled = open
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
        syncWidgetState(scheduleThumbnail: isVisualizerOpen || isNDIStreamingActive)
        broadcastWebSocketEvent(.videoUpdated(VideoState(local: localVideo, ndi: ndiVideo)))
    }

    public func startVisualizer(local: Bool? = nil, ndi: Bool? = nil) {
        if local == nil && ndi == nil {
            if !isVisualizerOpen {
                setVisualizerOpen(true)
            }
        } else {
            if local == true && !isVisualizerOpen {
                setVisualizerOpen(true)
            }
            if ndi == true && !ndiVideo.enabled {
                setNDIVideoEnabled(true)
            }
        }
        if playback.isPaused {
            mutatePlayback { $0.isPaused = false }
        }
    }

    public func stopVisualizer(local: Bool? = nil, ndi: Bool? = nil) {
        if local == nil && ndi == nil {
            if isVisualizerOpen || localVideo.enabled {
                setVisualizerOpen(false)
            }
            if ndiVideo.enabled {
                setNDIVideoEnabled(false)
            }
        } else {
            if local == true && (isVisualizerOpen || localVideo.enabled) {
                setVisualizerOpen(false)
            }
            if ndi == true && ndiVideo.enabled {
                setNDIVideoEnabled(false)
            }
        }
    }

    public func setControlPreviewVisible(_ visible: Bool) {
        guard isControlPreviewVisible != visible else { return }
        let wasIdle = isRenderIdle
        isControlPreviewVisible = visible
        updateRenderIdleState()
        if wasIdle && !isRenderIdle {
            scheduleWidgetThumbnailCapture(delayMilliseconds: 450)
        }
    }

    public func setVisualizerVisible(_ visible: Bool) {
        guard isVisualizerVisible != visible else { return }
        let wasIdle = isRenderIdle
        isVisualizerVisible = visible
        updateDisplaySyncState()
        renderCoordinator?.setTargetFPS(effectiveTargetFPS())
        updateRenderIdleState()
        if wasIdle && !isRenderIdle {
            scheduleWidgetThumbnailCapture(delayMilliseconds: 450)
        }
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
        mutateNDIVideo { current in
            current.enabled = enabled
            if !enabled {
                current.receiverCount = 0
            }
        }
    }

    public func toggleNDIVideo() {
        setNDIVideoEnabled(!ndiVideo.enabled)
    }

    public func mutateNDIVideo(_ mutate: (inout NDIVideoState) -> Void) {
        var copy = ndiVideo
        mutate(&copy)
        updateNDIVideo { _ in copy }
    }

    public func updateNDIVideo(_ transform: (NDIVideoState) -> NDIVideoState) {
        var updated = transform(ndiVideo).clamped()
        updated.receiverCount = updated.enabled ? (ndiVideoSink?.receiverCount ?? 0) : 0
        ndiVideo = updated
        applyNDIVideoConfiguration()
        applyResolvedRenderSize(immediate: true)
        renderCoordinator?.setTargetFPS(effectiveTargetFPS())
        updateDisplaySyncState()
        updateRenderIdleState()
        updateNDIActivityAssertion()
        syncNDIHUDBurnIn()
        persistAppSettings()
        syncWidgetState(scheduleThumbnail: isVisualizerOpen || isNDIStreamingActive)
        broadcastWebSocketEvent(.videoUpdated(VideoState(local: localVideo, ndi: updated)))
    }

    func applyNDIVideoConfiguration() {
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
                ndiVideo.receiverCount = 0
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

    func syncNDIVideoToCanvasResolution() {
        let targetW = max(16, renderWidth & ~1)
        let targetH = max(16, renderHeight & ~1)
        guard ndiVideo.width != targetW || ndiVideo.height != targetH else {
            persistAppSettings()
            return
        }
        mutateNDIVideo { current in
            current.width = targetW
            current.height = targetH
        }
    }

    func effectiveTargetFPS() -> Double {
        FramePacingPolicy.effectiveRenderTargetFPS(
            visualizerVisible: isVisualizerOpen,
            localEffectiveFPS: effectiveLocalDisplayFPS,
            ndiEnabled: ndiVideo.enabled,
            ndiFPS: ndiVideo.fps
        )
    }

    func updateDisplaySyncState() {
        renderCoordinator?.setDisplaySyncActive(visualizerDisplaySyncRequested && shouldUseDisplaySync)
    }

    func updateNDIActivityAssertion() {
        let tier: NDIActivityTier
        if isNDIStreamingActive {
            tier = .streaming
        } else if ndiVideo.enabled {
            tier = .standby
        } else {
            tier = .none
        }
        displaySleepManager.updateNDIActivity(tier: tier)
    }

    func syncNDIHUDBurnIn() {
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

    func updateRenderIdleState() {
        renderCoordinator?.setIdle(isRenderIdle)
    }

    public func setDisplayMode(_ mode: LocalDisplayMode, displayId: String? = nil) {
        let targetDisplay = displayId ?? localVideo.displayId
        localVideo.enabled = true
        localVideo.mode = mode
        localVideo.displayId = targetDisplay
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
        syncWidgetState(scheduleThumbnail: isVisualizerOpen || isNDIStreamingActive)
        broadcastWebSocketEvent(.videoUpdated(VideoState(local: localVideo, ndi: ndiVideo)))
    }

    public func recordLocalDisplayMode(_ mode: LocalDisplayMode) {
        guard localVideo.mode != mode else { return }
        localVideo.enabled = isVisualizerOpen
        localVideo.mode = mode
        persistAppSettings()
        syncWidgetState()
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

    func applyResolvedRenderSize(immediate: Bool) {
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
        setHUDMode(next)
    }

    public func setHUDMode(_ mode: HUDMode) {
        localVideo.hudMode = mode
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
        localVideo.fps = fps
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

    func updateDisplaySleepAssertion() {
        if isVisualizerOpen && !playback.isPaused {
            displaySleepManager.preventSleep()
        } else {
            displaySleepManager.allowSleep()
        }
    }

    func triggerHUDToast() {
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
}
