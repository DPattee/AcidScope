import AcidScopeProtocol
import AcidScopeRender
import Foundation

// MARK: - WidgetKit App Group Bridge & Software Updates

extension AcidScopeAppController {
    // MARK: - WidgetKit App Group Bridge

    public func currentWidgetSharedState(isRunning: Bool = true) -> WidgetSharedState {
        WidgetSharedState(
            schemaVersion: 1,
            updatedAt: Date(),
            isRunning: isRunning,
            hostPID: ProcessInfo.processInfo.processIdentifier,
            hostBundleIdentifier: Bundle.main.bundleIdentifier ?? AcidScopeAppGroupConstants.defaultHostBundleIdentifier,
            serverName: remoteControlSettings.serverName,
            apiEnabled: remoteControlSettings.enabled && isControlServerRunning,
            apiPort: controlServerBoundPort ?? remoteControlSettings.port,
            themeMode: themeMode.rawValue,
            appearanceMode: appearanceMode.rawValue,
            currentPresetId: currentPreset?.id,
            currentPresetTitle: currentPreset?.title,
            currentPresetAuthor: currentPreset?.author,
            isCurrentPresetFavorite: currentPreset?.isFavorite ?? false,
            activePlaylistName: activePlaylist?.name,
            isPaused: playback.isPaused,
            isPresetLocked: playback.isPresetLocked,
            isShuffled: playback.isShuffled,
            audioSourceName: activeAudioSource.displayName,
            audioSourceType: activeAudioSource.type,
            isAudioMuted: audioSettings.isMuted,
            isAudioSilent: telemetry.audioLevels.isSilent,
            isLocalVisualizerEnabled: isVisualizerOpen || localVideo.enabled,
            isNDIEnabled: ndiVideo.enabled,
            ndiStreamName: ndiVideo.streamName,
            ndiReceiverCount: ndiVideo.receiverCount,
            ndiPauseWhenNoReceivers: ndiVideo.pauseWhenNoReceivers,
            favoritePresets: cachedWidgetFavorites
        )
    }

    public func startWidgetCommandWatcher() {
        appGroupBridge.startWatchingCommands { [weak self] command in
            Task { @MainActor [weak self] in
                self?.handleWidgetCommand(command)
            }
        }
    }

    public func handleWidgetCommand(_ command: WidgetCommand) {
        let transition = command.transition ?? .soft
        switch command.action {
        case .nextPreset:
            nextPreset(transition: transition)
        case .previousPreset:
            previousPreset(transition: transition)
        case .randomPreset:
            randomPreset(transition: transition)
        case .toggleLock:
            toggleLock()
        case .setLock:
            guard let locked = command.boolValue else { return }
            mutatePlayback { $0.isPresetLocked = locked }
            triggerHUDToast()
        case .toggleNDI:
            if ndiVideo.enabled {
                stopVisualizer(ndi: true)
            } else {
                startVisualizer(ndi: true)
            }
        case .setNDI:
            guard let enabled = command.boolValue else { return }
            if enabled {
                startVisualizer(ndi: true)
            } else {
                stopVisualizer(ndi: true)
            }
        case .toggleVisualizer:
            if isVisualizerOpen || localVideo.enabled {
                stopVisualizer(local: true)
            } else {
                startVisualizer(local: true)
            }
        case .setVisualizer:
            guard let open = command.boolValue else { return }
            if open {
                startVisualizer(local: true)
            } else {
                stopVisualizer(local: true)
            }
        case .toggleMute:
            toggleMute()
        case .setMute:
            guard let muted = command.boolValue else { return }
            mutateAudioSettings { $0.isMuted = muted }
        case .selectPreset:
            guard let presetId = command.presetId,
                  let preset = presetManager.preset(matching: presetId),
                  !preset.isQuarantined else { return }
            selectPreset(id: preset.id, transition: transition)
        }
    }

    func refreshCachedWidgetFavorites() {
        cachedWidgetFavorites = Array(
            presets.lazy
                .filter { $0.isFavorite && !$0.isQuarantined }
                .prefix(4)
                .map { WidgetFavoritePreset(id: $0.id, slug: $0.slug, title: $0.title, author: $0.author) }
        )
    }

    private static func hasEquivalentWidgetContent(_ lhs: WidgetSharedState, _ rhs: WidgetSharedState) -> Bool {
        var a = lhs
        var b = rhs
        a.stateRevision = 0
        b.stateRevision = 0
        a.updatedAt = .distantPast
        b.updatedAt = .distantPast
        a.hasThumbnail = false
        b.hasThumbnail = false
        a.thumbnailUpdatedAt = nil
        b.thumbnailUpdatedAt = nil
        return a == b
    }

    func syncWidgetState(forceReload: Bool = false, scheduleThumbnail: Bool = false) {
        let candidate = currentWidgetSharedState(isRunning: true)
        if forceReload || lastSyncedWidgetState == nil || !Self.hasEquivalentWidgetContent(lastSyncedWidgetState!, candidate) {
            appGroupBridge.publishState(candidate, forceReload: forceReload)
            lastSyncedWidgetState = candidate
        }
        if scheduleThumbnail {
            scheduleWidgetThumbnailCapture()
        }
    }

    func scheduleWidgetThumbnailCapture(delayMilliseconds: Int = 450, reloadTimeline: Bool = true) {
        guard let encoder = snapshotEncoder, !isRenderIdle else { return }
        widgetThumbnailCaptureTask?.cancel()
        let bridge = appGroupBridge
        widgetThumbnailCaptureTask = Task.detached(priority: .utility) {
            if delayMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            }
            guard !Task.isCancelled else { return }
            guard let jpeg = await encoder.encodeJPEGAsync(width: 480, quality: 72), !Task.isCancelled else { return }
            bridge.publishThumbnail(jpeg, reloadTimeline: reloadTimeline)
        }
    }

    func startWidgetPeriodicThumbnailLoop() {
        widgetPeriodicThumbnailTask?.cancel()
        guard snapshotEncoder != nil else { return }
        widgetPeriodicThumbnailTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { break }
                guard !self.isRenderIdle, !self.playback.isPaused else { continue }
                self.scheduleWidgetThumbnailCapture(delayMilliseconds: 0, reloadTimeline: false)
            }
        }
    }

    // MARK: - Software Updates

    public func checkForUpdates() {
        guard softwareUpdaterState.isAvailable, softwareUpdaterState.canCheckForUpdates else { return }
        softwareUpdaterProvider.checkForUpdates()
    }

    public func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        guard softwareUpdaterState.isAvailable, softwareUpdaterState.isConfigured else { return }
        softwareUpdaterProvider.setAutomaticallyChecksForUpdates(enabled)
        softwareUpdaterState = softwareUpdaterProvider.state
    }

    public func setAutomaticallyDownloadsUpdates(_ enabled: Bool) {
        guard softwareUpdaterState.isAvailable, softwareUpdaterState.isConfigured else { return }
        if enabled && !softwareUpdaterState.automaticallyChecksForUpdates { return }
        softwareUpdaterProvider.setAutomaticallyDownloadsUpdates(enabled)
        softwareUpdaterState = softwareUpdaterProvider.state
    }
}
