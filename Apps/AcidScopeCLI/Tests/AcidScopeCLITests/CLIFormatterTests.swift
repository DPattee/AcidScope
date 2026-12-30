import AcidScopeProtocol
import Foundation
import Testing
@testable import AcidScopeCLICore

struct CLIFormatterTests {
    private func sampleSnapshot() -> AppStateSnapshot {
        let now = Date(timeIntervalSince1970: 1_734_738_000)
        return AppStateSnapshot(
            serverId: "srv-1",
            serverName: "Studio Mac",
            updatedAt: now,
            playback: PlaybackState(
                isPaused: false,
                isPresetLocked: true,
                isShuffled: true,
                presetDurationSec: 30,
                softCutDurationSec: 3,
                beatSensitivity: 1.5
            ),
            currentPreset: PresetInfo(
                id: "p1",
                slug: "neon-oscilloscope",
                title: "Neon Oscilloscope",
                author: "AcidScope",
                folder: "Starter",
                fileName: "AcidScope - Neon Oscilloscope.milk",
                isFavorite: true,
                tags: ["retro"]
            ),
            historyIndex: 1,
            presetCount: 15,
            activePlaylistId: "pl-1",
            activePlaylistSlug: "late-night",
            activePlaylistName: "Late Night",
            audio: AudioState(
                activeSource: ActiveAudioSource(type: .systemTap, displayName: "System Audio"),
                settings: AudioSettings(isMuted: false)
            ),
            video: VideoState(
                local: LocalVideoState(enabled: true, mode: .windowed, fps: 60),
                ndi: NDIVideoState(enabled: true, streamName: "AcidScope", width: 1920, height: 1080, fps: 60, pixelFormat: .uyvy, receiverCount: 2)
            ),
            metrics: RenderMetrics(renderFps: 59.9, gpuFrameMs: 4.1, ndiReceiverCount: 2, droppedFrames: 0)
        )
    }

    @Test func formatsHumanReadableOutputsAndJSONRoundTrip() throws {
        let snapshot = sampleSnapshot()
        let statusText = CLIFormatter.formatStatus(snapshot)
        #expect(statusText.contains("Studio Mac"))
        #expect(statusText.contains("Neon Oscilloscope"))
        #expect(statusText.contains("Late Night"))
        #expect(statusText.contains("UYVY"))
        #expect(statusText.contains("2 rx"))

        let json = try CLIFormatter.prettyJSON(snapshot)
        let decoded = try AcidScopeJSONCodec.makeDecoder().decode(AppStateSnapshot.self, from: Data(json.utf8))
        #expect(decoded == snapshot)

        let compact = try CLIFormatter.compactJSON(WebSocketEvent.pong(42))
        #expect(!compact.contains("\n"))
        #expect(compact.contains("\"type\":\"pong\""))

        let presetText = CLIFormatter.formatPresetList(PresetListResponse(items: [snapshot.currentPreset!], totalCount: 1, limit: 50, offset: 0))
        #expect(presetText.contains("neon-oscilloscope"))
        #expect(presetText.contains("[retro]"))

        let playlistsText = CLIFormatter.formatPlaylists(
            [PresetPlaylist(id: "pl-1", name: "Late Night", presetIds: ["p1"])],
            activeId: "pl-1"
        )
        #expect(playlistsText.hasPrefix("*"))

        let tagsText = CLIFormatter.formatTags([TagSummary(tag: "retro", count: 3)])
        #expect(tagsText.contains("retro"))
        #expect(tagsText.contains("(3)"))

        let discoverText = CLIFormatter.formatDiscoveredHosts([
            DiscoveredAcidScopeHost(name: "Studio Mac", host: "192.168.1.10", port: 8765, serverId: "srv-1")
        ])
        #expect(discoverText.contains("192.168.1.10:8765"))
    }

    @Test func generatesCompletionsForAllSupportedShells() {
        let zsh = AcidScopeCommand.completionScript(for: .zsh)
        let bash = AcidScopeCommand.completionScript(for: .bash)
        let fish = AcidScopeCommand.completionScript(for: .fish)
        let ps = PowerShellCompletions.generate()

        #expect(zsh.contains("acidscope"))
        #expect(bash.contains("acidscope"))
        #expect(fish.contains("acidscope"))
        #expect(ps.contains("Register-ArgumentCompleter"))
        #expect(ps.contains("acidscope"))
        #expect(ps.contains("powershell"))
        #expect(ps.contains("$valueFlags"))
    }

    @Test func redactsTokensInConfigJSONOutput() throws {
        let config = CLIConfigFile(
            defaultProfile: "studio",
            profiles: [
                "studio": CLIProfile(
                    name: "studio",
                    baseURL: "http://192.168.1.50:8765",
                    token: "super-secret-bearer-token",
                    serverId: "srv-studio",
                    serverName: "Studio Mac",
                    clientId: "cli-1",
                    pairedAt: Date(timeIntervalSince1970: 1_734_738_000)
                )
            ]
        )
        let redacted = try CLIFormatter.prettyJSON(RedactedCLIConfigOutput(from: config))
        #expect(!redacted.contains("super-secret-bearer-token"))
        #expect(redacted.contains("\"hasToken\" : true"))
        #expect(redacted.contains("studio"))
    }
}
