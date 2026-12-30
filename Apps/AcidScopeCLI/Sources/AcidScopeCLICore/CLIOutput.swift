import AcidScopeProtocol
import Foundation

public struct CLIOutputWriter: Sendable {
    private let stdoutHandler: @Sendable (String) -> Void
    private let stderrHandler: @Sendable (String) -> Void

    public init(
        stdout: @escaping @Sendable (String) -> Void,
        stderr: @escaping @Sendable (String) -> Void
    ) {
        self.stdoutHandler = stdout
        self.stderrHandler = stderr
    }

    public static let standard = CLIOutputWriter(
        stdout: { text in
            if let data = text.data(using: .utf8) {
                FileHandle.standardOutput.write(data)
            }
        },
        stderr: { text in
            if let data = text.data(using: .utf8) {
                FileHandle.standardError.write(data)
            }
        }
    )

    public func writeLine(_ line: String) {
        stdoutHandler(line + "\n")
    }

    public func write(_ text: String) {
        stdoutHandler(text)
    }

    public func writeError(_ text: String) {
        stderrHandler(text)
    }

    public func writeErrorLine(_ line: String) {
        stderrHandler(line + "\n")
    }
}

public struct RedactedCLIProfile: Codable, Equatable, Sendable {
    public let name: String
    public let baseURL: String
    public let serverId: String?
    public let serverName: String?
    public let clientId: String?
    public let pairedAt: Date
    public let hasToken: Bool

    public init(from profile: CLIProfile) {
        self.name = profile.name
        self.baseURL = profile.baseURL
        self.serverId = profile.serverId
        self.serverName = profile.serverName
        self.clientId = profile.clientId
        self.pairedAt = profile.pairedAt
        self.hasToken = !profile.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public struct RedactedCLIConfigOutput: Codable, Equatable, Sendable {
    public let version: Int
    public let defaultProfile: String?
    public let profiles: [String: RedactedCLIProfile]

    public init(from config: CLIConfigFile) {
        self.version = config.version
        self.defaultProfile = config.defaultProfile
        self.profiles = config.profiles.mapValues { RedactedCLIProfile(from: $0) }
    }
}

public struct SnapshotResult: Codable, Equatable, Sendable {
    public let path: String
    public let bytes: Int
    public let width: Int

    public init(path: String, bytes: Int, width: Int) {
        self.path = path
        self.bytes = bytes
        self.width = width
    }
}

public enum CLIFormatter: Sendable {
    public static func prettyJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = AcidScopeJSONCodec.makeEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    public static func compactJSON<T: Encodable>(_ value: T) throws -> String {
        let encoder = AcidScopeJSONCodec.makeEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(value)
        return String(decoding: data, as: UTF8.self)
    }

    public static func formatStatus(_ snapshot: AppStateSnapshot) -> String {
        var lines: [String] = []
        lines.append("Server:    \(snapshot.serverName) (\(snapshot.serverId))")
        if let preset = snapshot.currentPreset {
            var badges: [String] = []
            if preset.isFavorite { badges.append("fav") }
            if preset.isQuarantined { badges.append("quarantined") }
            let suffix = badges.isEmpty ? "" : " [\(badges.joined(separator: ", "))]"
            let author = preset.author.map { "\($0) — " } ?? ""
            lines.append("Preset:    \(author)\(preset.title) (\(preset.slug))\(suffix)")
        } else {
            lines.append("Preset:    (none)")
        }
        if let playlistName = snapshot.activePlaylistName {
            let slug = snapshot.activePlaylistSlug.map { " (\($0))" } ?? ""
            lines.append("Playlist:  \(playlistName)\(slug)")
        } else {
            lines.append("Playlist:  All Presets (\(snapshot.presetCount))")
        }
        let pb = snapshot.playback
        let stateFlags = [
            pb.isPaused ? "paused" : "playing",
            pb.isPresetLocked ? "locked" : "unlocked",
            pb.isShuffled ? "shuffle" : "sequential"
        ].joined(separator: ", ")
        lines.append(String(
            format: "Playback:  %@ | dur %.1fs | soft-cut %.1fs | beat %.2fx",
            stateFlags,
            pb.presetDurationSec,
            pb.softCutDurationSec,
            pb.beatSensitivity
        ))
        let src = snapshot.audio.activeSource
        let muteLabel = snapshot.audio.settings.isMuted ? "muted" : "live"
        let silenceLabel = snapshot.audio.isSilent ? " (silent)" : ""
        lines.append("Audio:     \(src.displayName) [\(src.type.rawValue)] — \(muteLabel)\(silenceLabel)")
        let local = snapshot.video.local
        lines.append("Local:     \(local.enabled ? "on" : "off") (\(local.mode.rawValue), \(local.fps) fps)")
        let ndi = snapshot.video.ndi
        lines.append(String(
            format: "NDI:       %@ (%@, %dx%d@%.0f, %@, %d rx)",
            ndi.enabled ? "on" : "off",
            ndi.streamName,
            ndi.width,
            ndi.height,
            ndi.fps,
            ndi.pixelFormat.rawValue.uppercased(),
            ndi.receiverCount
        ))
        let m = snapshot.metrics
        lines.append(String(
            format: "Metrics:   %.1f fps | %.2f ms | %d dropped",
            m.renderFps,
            m.gpuFrameMs,
            m.droppedFrames
        ))
        return lines.joined(separator: "\n")
    }

    public static func formatPresetList(_ response: PresetListResponse) -> String {
        if response.items.isEmpty {
            return "No presets found (total: \(response.totalCount))."
        }
        var lines: [String] = []
        lines.append("Showing \(response.items.count) of \(response.totalCount) preset(s) (offset \(response.offset)):")
        for preset in response.items {
            var markers: [String] = []
            if preset.isFavorite { markers.append("*") }
            if preset.isQuarantined { markers.append("!") }
            let marker = markers.isEmpty ? " " : markers.joined()
            let author = preset.author.map { "\($0) - " } ?? ""
            let tags = preset.tags.isEmpty ? "" : "  [\(preset.tags.joined(separator: ", "))]"
            lines.append("\(marker) \(preset.slug)\t\(author)\(preset.title)\(tags)")
        }
        return lines.joined(separator: "\n")
    }

    public static func formatPlaylists(_ playlists: [PresetPlaylist], activeId: String? = nil) -> String {
        if playlists.isEmpty {
            return "No playlists configured."
        }
        var lines: [String] = []
        for playlist in playlists {
            let marker = (playlist.id == activeId) ? "*" : " "
            lines.append("\(marker) \(playlist.slug)\t\(playlist.name) (\(playlist.presetIds.count) preset(s))")
        }
        return lines.joined(separator: "\n")
    }

    public static func formatTags(_ tags: [TagSummary]) -> String {
        if tags.isEmpty {
            return "No tags found."
        }
        return tags.map { "\($0.tag)\t(\($0.count))" }.joined(separator: "\n")
    }

    public static func formatPlayback(_ playback: PlaybackState) -> String {
        let mode = [
            playback.isPaused ? "paused" : "playing",
            playback.isPresetLocked ? "locked" : "unlocked",
            playback.isShuffled ? "shuffle" : "sequential"
        ].joined(separator: ", ")
        return String(
            format: "Playback: %@ | dur %.1fs | soft-cut %.1fs | beat %.2fx",
            mode,
            playback.presetDurationSec,
            playback.softCutDurationSec,
            playback.beatSensitivity
        )
    }

    public static func formatAudio(_ audio: AudioState) -> String {
        let muteLabel = audio.settings.isMuted ? "muted" : "unmuted"
        return "Audio: \(audio.activeSource.displayName) — \(muteLabel)"
    }

    public static func formatDiscoveredHosts(_ hosts: [DiscoveredAcidScopeHost]) -> String {
        if hosts.isEmpty {
            return "No AcidScope instances discovered on the local network."
        }
        var lines: [String] = []
        for host in hosts {
            let idSuffix = host.serverId.map { "  id=\($0)" } ?? ""
            lines.append("\(host.name)\t\(host.host):\(host.port)\(idSuffix)")
        }
        return lines.joined(separator: "\n")
    }

    public static func formatProfiles(_ config: CLIConfigFile) -> String {
        if config.profiles.isEmpty {
            return "No saved profiles. Run 'acidscope pair' to add one."
        }
        let sorted = config.profiles.values.sorted { $0.name < $1.name }
        return sorted.map { profile in
            let marker = (profile.name == config.defaultProfile) ? "*" : " "
            let serverLabel = profile.serverName.map { " (\($0))" } ?? ""
            return "\(marker) \(profile.name)\t\(profile.baseURL)\(serverLabel)"
        }.joined(separator: "\n")
    }

    public static func formatWatchEvent(_ event: WebSocketEvent) -> String {
        switch event {
        case .stateSnapshot(let snapshot):
            let preset = snapshot.currentPreset?.title ?? "(none)"
            return "[state.snapshot] preset=\"\(preset)\" local=\(snapshot.video.local.enabled ? "on" : "off") ndi=\(snapshot.video.ndi.enabled ? "on" : "off")"
        case .presetChanged(let payload):
            return "[preset.changed] \"\(payload.currentPreset.title)\" (\(payload.currentPreset.slug)) transition=\(payload.transition.rawValue)"
        case .playlistsUpdated(let playlists):
            return "[playlists.updated] count=\(playlists.count)"
        case .playbackUpdated(let pb):
            return String(
                format: "[playback.updated] paused=%@ locked=%@ shuffle=%@ dur=%.1fs beat=%.2fx",
                pb.isPaused ? "true" : "false",
                pb.isPresetLocked ? "true" : "false",
                pb.isShuffled ? "true" : "false",
                pb.presetDurationSec,
                pb.beatSensitivity
            )
        case .audioUpdated(let audio):
            return "[audio.updated] source=\"\(audio.activeSource.displayName)\" muted=\(audio.settings.isMuted)"
        case .audioSourcesChanged(let sources):
            return "[audio.sources_changed] apps=\(sources.runningApps.count) devices=\(sources.inputDevices.count) ndi=\(sources.ndiSources.count)"
        case .audioLevels(let lvl):
            return String(
                format: "[audio.levels] rms=(%.2f, %.2f) peak=(%.2f, %.2f) b/m/t=(%.2f, %.2f, %.2f)%@",
                lvl.rmsL, lvl.rmsR, lvl.peakL, lvl.peakR, lvl.bass, lvl.mid, lvl.treble,
                lvl.isSilent ? " silent" : ""
            )
        case .videoUpdated(let video):
            return "[video.updated] local=\(video.local.enabled ? "on" : "off") ndi=\(video.ndi.enabled ? "on" : "off") rx=\(video.ndi.receiverCount)"
        case .metricsUpdated(let m):
            return String(
                format: "[metrics.updated] fps=%.1f gpu=%.2fms rx=%d dropped=%d",
                m.renderFps, m.gpuFrameMs, m.ndiReceiverCount, m.droppedFrames
            )
        case .pong(let ts):
            return "[pong] ts=\(ts)"
        }
    }

    public static func formatSnapshot(_ result: SnapshotResult) -> String {
        "Saved snapshot (\(result.bytes) bytes, width \(result.width)px) to \(result.path)"
    }
}
