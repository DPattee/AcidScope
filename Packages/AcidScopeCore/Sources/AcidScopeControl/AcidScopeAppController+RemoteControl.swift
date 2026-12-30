import AcidScopePresets
import AcidScopeProtocol
import AcidScopeRender
import Foundation

// MARK: - Remote Control API, Bonjour, Auth & Launch at Login

extension AcidScopeAppController {
    public func refreshPrimaryLANIPv4() {
        Task.detached(priority: .utility) { [weak self] in
            let ip = LocalNetworkAddressResolver.primaryLANIPv4()
            await MainActor.run { [weak self] in
                guard let self, self.cachedPrimaryLANIPv4 != ip else { return }
                self.cachedPrimaryLANIPv4 = ip
            }
        }
    }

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
            metrics: telemetry.metrics
        )
    }

    public func currentAudioState() -> AudioState {
        AudioState(
            activeSource: activeAudioSource,
            settings: audioSettings,
            systemTapAvailable: true,
            permissionStatus: audioPermissionStatus,
            isSilent: telemetry.audioLevels.isSilent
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
        controlServerStartGeneration &+= 1
        let startGen = controlServerStartGeneration
        controlServerError = nil
        refreshPrimaryLANIPv4()

        let targetPort = overridePort ?? remoteControlSettings.port
        let host = remoteControlSettings.localhostOnly ? "127.0.0.1" : "0.0.0.0"

        await authManager.updateServerIdentity(serverId: serverId, serverName: remoteControlSettings.serverName)

        do {
            let localToken = try await tokenStore.loadOrCreateLocalToken(port: targetPort)
            guard !Task.isCancelled, controlServerStartGeneration == startGen else { return nil }
            await authManager.setLocalToken(localToken)
        } catch {
            Self.logger.error("Failed to persist local auth token: \(error.localizedDescription, privacy: .public)")
        }

        guard !Task.isCancelled, controlServerStartGeneration == startGen else { return nil }

        do {
            let actualPort = try await server.start(host: host, port: targetPort)
            guard !Task.isCancelled, controlServerStartGeneration == startGen else { return nil }
            if actualPort != targetPort {
                _ = try? await tokenStore.loadOrCreateLocalToken(port: actualPort)
            }
            isControlServerRunning = true
            controlServerBoundPort = actualPort
            controlServerError = nil

            if remoteControlSettings.bonjourEnabled && !remoteControlSettings.localhostOnly {
                do {
                    try bonjourAdvertiser.start(
                        name: remoteControlSettings.serverName,
                        port: actualPort,
                        serverId: serverId
                    )
                    bonjourError = nil
                } catch {
                    bonjourError = error.localizedDescription
                }
            } else {
                bonjourAdvertiser.stop()
                bonjourError = nil
            }
            syncWidgetState()
            return actualPort
        } catch {
            if error is CancellationError || Task.isCancelled || controlServerStartGeneration != startGen {
                return nil
            }
            isControlServerRunning = false
            controlServerBoundPort = nil
            controlServerError = error.localizedDescription
            bonjourAdvertiser.stop()
            syncWidgetState()
            return nil
        }
    }

    public func stopControlServer() {
        controlServerStartGeneration &+= 1
        controlServerTask?.cancel()
        controlServerTask = nil
        bonjourAdvertiser.stop()
        let auth = authManager
        guard let server = controlAPIServer else {
            Task { await auth.cancelPairingSession() }
            return
        }
        controlServerTask = Task { @MainActor [weak self] in
            await auth.cancelPairingSession()
            await server.stop()
            self?.isControlServerRunning = false
            self?.controlServerBoundPort = nil
            self?.syncWidgetState()
        }
    }

    public func stopControlServerAsync() async {
        controlServerStartGeneration &+= 1
        controlServerTask?.cancel()
        controlServerTask = nil
        bonjourAdvertiser.stop()
        await authManager.cancelPairingSession()
        await controlAPIServer?.stop()
        isControlServerRunning = false
        controlServerBoundPort = nil
        syncWidgetState()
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
        syncWidgetState()

        let auth = authManager
        let sid = serverId
        Task {
            await auth.updateServerIdentity(serverId: sid, serverName: normalized.serverName)
        }

        guard restartIfNeeded else { return }
        if normalized.enabled {
            startControlServer()
        } else {
            stopControlServer()
        }
    }

    public func startPairingSession() {
        refreshPrimaryLANIPv4()
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.authManager.startPairingSession()
        }
    }

    public func cancelPairingSession() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.authManager.cancelPairingSession()
        }
    }

    public func revokePairedClient(id: String) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.authManager.revokeClient(id: id)
        }
    }

    public func pairingURL(for session: PairingSession? = nil) -> AcidScopePairingURL? {
        guard let active = session ?? activePairingSession else { return nil }
        let port = controlServerBoundPort ?? remoteControlSettings.port
        return AcidScopePairingURL(
            serverId: serverId,
            host: apiDisplayHost,
            port: port,
            pin: active.pin
        )
    }

    // MARK: - Launch at Login

    public func refreshLaunchAtLoginStatus() {
        let updated = launchAtLoginProvider.status()
        launchAtLoginStatus = updated
        if updated == .enabled || updated == .notRegistered {
            launchAtLoginError = nil
        }
    }

    public func setLaunchAtLoginEnabled(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try launchAtLoginProvider.register()
            } else {
                try launchAtLoginProvider.unregister()
            }
            launchAtLoginStatus = launchAtLoginProvider.status()
        } catch {
            let updated = launchAtLoginProvider.status()
            launchAtLoginStatus = updated
            if enabled && updated == .requiresApproval {
                launchAtLoginError = nil
            } else {
                launchAtLoginError = error.localizedDescription
                Self.logger.error("Failed to update Launch at Login (enabled=\(enabled, privacy: .public)): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public func openLoginItemsSettings() {
        launchAtLoginProvider.openSystemSettings()
    }

    // MARK: - Ordered WebSocket Broadcasting

    func broadcastWebSocketEvent(_ event: WebSocketEvent) {
        eventBroadcaster.send(event)
    }

    func broadcastPresetChanged(transition: TransitionType) {
        guard let preset = currentPreset else { return }
        let payload = PresetChangedPayload(
            currentPreset: preset,
            historyIndex: presetManager.historyIndex,
            transition: transition
        )
        broadcastWebSocketEvent(.presetChanged(payload))
    }

    // MARK: - Control API Handler Assembly

    func makeControlAPIHandlers() -> ControlAPIHandlers {
        // Thread-safe collaborators captured directly so read-only REST endpoints
        // (`listPresets`, `listPlaylists`, `listTags`, `snapshot.jpg`) execute off `@MainActor`.
        let presetManager = self.presetManager
        let snapshotEncoder = self.snapshotEncoder

        return ControlAPIHandlers(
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
                            audio: AudioState(activeSource: .stopped)
                        )
                    }
                    return self.currentSnapshot()
                }
            },
            startVisualizer: { [weak self] request in
                await MainActor.run {
                    guard let self else {
                        return AppStateSnapshot(
                            serverId: "unknown",
                            serverName: "AcidScope",
                            audio: AudioState(activeSource: .stopped)
                        )
                    }
                    self.startVisualizer(local: request.local, ndi: request.ndi)
                    return self.currentSnapshot()
                }
            },
            stopVisualizer: { [weak self] request in
                await MainActor.run {
                    guard let self else {
                        return AppStateSnapshot(
                            serverId: "unknown",
                            serverName: "AcidScope",
                            audio: AudioState(activeSource: .stopped)
                        )
                    }
                    self.stopVisualizer(local: request.local, ndi: request.ndi)
                    return self.currentSnapshot()
                }
            },
            listPresets: { query, favoritesOnly, tag, playlistId, limit, offset in
                presetManager.listPage(
                    query: query,
                    folder: nil,
                    favoritesOnly: favoritesOnly,
                    tag: tag,
                    playlistId: playlistId,
                    limit: limit,
                    offset: offset
                )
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
                            audio: AudioState(activeSource: .stopped)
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
                            audio: AudioState(activeSource: .stopped)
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
                    let transition = request.transition ?? .soft
                    guard self.randomPreset(
                        favoritesOnly: request.favoritesOnly ?? false,
                        playlistId: resolvedPlaylistId,
                        tag: request.tag,
                        transition: transition
                    ) else {
                        throw ControlAPIError.notFound("No matching presets found.")
                    }
                    return self.currentSnapshot()
                }
            },
            listPlaylists: {
                presetManager.playlists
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
            listTags: {
                presetManager.allTags()
            },
            patchPlayback: { [weak self] request in
                try await MainActor.run {
                    guard let self else {
                        throw ControlAPIError.serviceUnavailable("Controller unavailable.")
                    }
                    self.mutatePlayback { p in
                        if let v = request.isPaused { p.isPaused = v }
                        if let v = request.isPresetLocked { p.isPresetLocked = v }
                        if let v = request.isShuffled { p.isShuffled = v }
                        if let v = request.presetDurationSec { p.presetDurationSec = max(1.0, min(v, 3600.0)) }
                        if let v = request.softCutDurationSec { p.softCutDurationSec = max(0.0, min(v, 30.0)) }
                        if let v = request.beatSensitivity { p.beatSensitivity = max(0.0, min(v, 5.0)) }
                    }
                    return self.playback
                }
            },
            setAudioMuted: { [weak self] request in
                await MainActor.run {
                    guard let self else { return AudioState(activeSource: .stopped) }
                    self.mutateAudioSettings { $0.isMuted = request.isMuted }
                    return self.currentAudioState()
                }
            },
            fetchSnapshotJPEG: { width in
                await snapshotEncoder?.encodeJPEGAsync(width: width, quality: 75)
            }
        )
    }
}
