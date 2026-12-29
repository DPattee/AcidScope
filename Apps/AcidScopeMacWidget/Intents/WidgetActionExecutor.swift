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
        if state.apiEnabled,
           let auth,
           !auth.token.isEmpty,
           auth.port > 0 {
            let port = auth.port
            if let baseURL = URL(string: "http://127.0.0.1:\(port)") {
                let client = AcidScopeAPIClient(baseURL: baseURL, bearerToken: auth.token, session: session)
                if await executeHTTP(action, client: client, state: state, presetId: presetId, transition: transition) {
                    return
                }
            }
        }

        // Fallback: enqueue atomic command file and briefly wait for consumption / revision bump
        // so WidgetKit's immediate post-intent reload renders updated state.
        let command = WidgetCommand(
            action: action,
            presetId: presetId,
            transition: transition
        )
        let baselineRevision = state.stateRevision
        guard let commandFileURL = try? storage.enqueueCommand(command) else {
            return
        }

        let fm = FileManager.default
        let deadline = Date().addingTimeInterval(0.30)
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(15))
            if let latest = storage.readState(), latest.stateRevision > baselineRevision {
                break
            }
            if !fm.fileExists(atPath: commandFileURL.path) {
                // Give the main actor one short turn to flush updated state to disk.
                try? await Task.sleep(for: .milliseconds(25))
                break
            }
        }
    }

    private static func executeHTTP(
        _ action: WidgetCommandAction,
        client: AcidScopeAPIClient,
        state: WidgetSharedState,
        presetId: String?,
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
                _ = try await client.patchPlayback(PlaybackPatchRequest(isPresetLocked: true))
            case .toggleNDI:
                if state.isNDIEnabled {
                    _ = try await client.stopVisualizer(VisualizerLifecycleRequest(ndi: true))
                } else {
                    _ = try await client.startVisualizer(VisualizerLifecycleRequest(ndi: true))
                }
            case .setNDI:
                _ = try await client.startVisualizer(VisualizerLifecycleRequest(ndi: true))
            case .toggleVisualizer:
                if state.isLocalVisualizerEnabled {
                    _ = try await client.stopVisualizer(VisualizerLifecycleRequest(local: true))
                } else {
                    _ = try await client.startVisualizer(VisualizerLifecycleRequest(local: true))
                }
            case .setVisualizer:
                _ = try await client.startVisualizer(VisualizerLifecycleRequest(local: true))
            case .toggleMute:
                _ = try await client.setAudioMuted(AudioMuteRequest(isMuted: !state.isAudioMuted))
            case .setMute:
                _ = try await client.setAudioMuted(AudioMuteRequest(isMuted: true))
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
