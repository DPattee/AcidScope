import AcidScopeProtocol
import AppKit
import Foundation

/// Executes interactive widget actions via the loopback REST API with a fast timeout,
/// falling back to atomic command files in the shared App Group when the API is disabled
/// or temporarily unreachable while the host app is running.
enum WidgetActionExecutor {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 1.5
        config.timeoutIntervalForResource = 2.0
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static func perform(
        _ action: WidgetCommandAction,
        presetId: String? = nil,
        boolValue: Bool? = nil,
        transition: TransitionType = .soft
    ) async {
        guard let containerURL = AcidScopeAppGroupConstants.defaultContainerURL() else {
            return
        }

        let storage = WidgetAppGroupStorage(containerURL: containerURL)
        guard let state = storage.readState() else {
            return
        }

        let isAlive = state.isRunning
            && !NSRunningApplication.runningApplications(withBundleIdentifier: state.hostBundleIdentifier).isEmpty
        guard isAlive else {
            return
        }

        let auth = storage.readAuth()
        let port = state.apiPort > 0 ? state.apiPort : (auth?.port ?? 0)
        if state.apiEnabled,
           let auth,
           !auth.token.isEmpty,
           port > 0 {
            if let baseURL = URL(string: "http://127.0.0.1:\(port)") {
                let client = AcidScopeAPIClient(baseURL: baseURL, bearerToken: auth.token, session: session)
                if await executeHTTP(
                    action,
                    client: client,
                    state: state,
                    presetId: presetId,
                    boolValue: boolValue,
                    transition: transition
                ) {
                    return
                }
            }
        }

        // Fallback: enqueue atomic command file and wait for stateRevision bump
        // so WidgetKit's immediate post-intent reload renders updated state.
        let command = WidgetCommand(
            action: action,
            presetId: presetId,
            boolValue: boolValue,
            transition: transition
        )
        let baselineRevision = state.stateRevision
        guard (try? storage.enqueueCommand(command)) != nil else {
            return
        }

        let deadline = Date().addingTimeInterval(0.30)
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(15))
            if let latest = storage.readState(), latest.stateRevision > baselineRevision {
                break
            }
        }
    }

    private static func executeHTTP(
        _ action: WidgetCommandAction,
        client: AcidScopeAPIClient,
        state: WidgetSharedState,
        presetId: String?,
        boolValue: Bool?,
        transition: TransitionType
    ) async -> Bool {
        do {
            switch action {
            case .nextPreset:
                _ = try await client.nextPreset(PresetStepRequest(transition: transition))
            case .previousPreset:
                _ = try await client.previousPreset(PresetStepRequest(transition: transition))
            case .randomPreset:
                _ = try await client.randomPreset(PresetRandomRequest(transition: transition))
            case .toggleLock:
                _ = try await client.patchPlayback(PlaybackPatchRequest(isPresetLocked: !state.isPresetLocked))
            case .setLock:
                guard let locked = boolValue else { return false }
                _ = try await client.patchPlayback(PlaybackPatchRequest(isPresetLocked: locked))
            case .toggleNDI:
                if state.isNDIEnabled {
                    _ = try await client.stopVisualizer(VisualizerLifecycleRequest(ndi: true))
                } else {
                    _ = try await client.startVisualizer(VisualizerLifecycleRequest(ndi: true))
                }
            case .setNDI:
                guard let enabled = boolValue else { return false }
                if enabled {
                    _ = try await client.startVisualizer(VisualizerLifecycleRequest(ndi: true))
                } else {
                    _ = try await client.stopVisualizer(VisualizerLifecycleRequest(ndi: true))
                }
            case .toggleVisualizer:
                if state.isLocalVisualizerEnabled {
                    _ = try await client.stopVisualizer(VisualizerLifecycleRequest(local: true))
                } else {
                    _ = try await client.startVisualizer(VisualizerLifecycleRequest(local: true))
                }
            case .setVisualizer:
                guard let open = boolValue else { return false }
                if open {
                    _ = try await client.startVisualizer(VisualizerLifecycleRequest(local: true))
                } else {
                    _ = try await client.stopVisualizer(VisualizerLifecycleRequest(local: true))
                }
            case .toggleMute:
                _ = try await client.setAudioMuted(AudioMuteRequest(isMuted: !state.isAudioMuted))
            case .setMute:
                guard let muted = boolValue else { return false }
                _ = try await client.setAudioMuted(AudioMuteRequest(isMuted: muted))
            case .selectPreset:
                guard let presetId, !presetId.isEmpty else { return false }
                _ = try await client.selectPreset(PresetSelectRequest(presetId: presetId, transition: transition))
            }
            return true
        } catch {
            return false
        }
    }
}
