import AcidScopeProtocol
import ArgumentParser
import Foundation

// MARK: - Global Options

public struct GlobalOptions: ParsableArguments {
    @Option(name: .long, help: "Target AcidScope host or URL (e.g. 192.168.1.10:8765 or http://host:port).")
    public var host: String?

    @Option(name: .long, help: "Named pairing profile from config.json.")
    public var profile: String?

    @Option(name: .long, help: "Explicit Bearer token.")
    public var token: String?

    @Flag(name: .long, help: "Emit machine-readable JSON output.")
    public var json: Bool = false

    public init() {}

    public func makeClient(env: CLIEnvironment = CLIRuntime.current) throws -> (AcidScopeAPIClient, ResolvedConnection) {
        let resolved = try ConnectionResolver.resolve(
            hostFlag: host,
            profileFlag: profile,
            tokenFlag: token,
            configStore: env.configStore,
            environment: env.processEnvironment
        )
        return (env.apiClientFactory(resolved.baseURL, resolved.bearerToken), resolved)
    }
}

public enum CLIUsageError: Error, LocalizedError, Sendable {
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

// MARK: - Root Command

public struct AcidScopeCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "acidscope",
        abstract: "Remote control CLI for the AcidScope real-time audio visualizer.",
        version: CLIVersion.current,
        subcommands: [
            DiscoverCommand.self,
            PairCommand.self,
            ProfileCommand.self,
            StatusCommand.self,
            VisualizerCommand.self,
            PresetCommand.self,
            PlaylistCommand.self,
            TagCommand.self,
            PlaybackCommand.self,
            AudioCommand.self,
            WatchCommand.self,
            SnapshotCommand.self,
            CompletionsCommand.self
        ]
    )

    @OptionGroup public var globals: GlobalOptions

    public init() {}
}

// MARK: - Discover

public struct DiscoverCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "discover",
        abstract: "Discover AcidScope instances on the local network."
    )

    @OptionGroup public var globals: GlobalOptions

    @Option(name: .long, help: "Discovery timeout in seconds.")
    public var timeout: Double = 2.0

    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        guard timeout.isFinite && timeout > 0 else {
            throw ValidationError("Timeout must be a finite number greater than 0.")
        }
        let hosts = try await env.discoverer.discover(timeout: timeout)
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(hosts))
        } else {
            env.output.writeLine(CLIFormatter.formatDiscoveredHosts(hosts))
        }
    }
}

// MARK: - Pair

public struct PairCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "pair",
        abstract: "Pair with an AcidScope host using a 6-digit PIN or pairing URI."
    )

    @OptionGroup public var globals: GlobalOptions

    @Option(name: .long, help: "6-digit pairing PIN displayed in AcidScope.")
    public var pin: String?

    @Option(name: .long, help: "Friendly client name shown in Paired Clients.")
    public var name: String?

    @Option(name: .long, help: "QR pairing URI (acidscope://pair?id=...&host=...&port=...&pin=...).")
    public var uri: String?

    @Flag(name: .long, help: "Set the newly paired profile as the default profile.")
    public var setDefault: Bool = false

    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let parsedURI = uri.flatMap { AcidScopePairingURL.parse($0) }
        if uri != nil && parsedURI == nil {
            throw ValidationError("Invalid pairing URI. Expected acidscope://pair?id=...&host=...&port=...&pin=...")
        }

        let targetURL: URL
        let envHost = env.processEnvironment["ACIDSCOPE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
            ?? env.processEnvironment["ACIDSCOPE_HOST"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
        if let parsedURI {
            guard let baseURL = parsedURI.baseURL else {
                throw ValidationError("Invalid host in pairing URI.")
            }
            targetURL = baseURL
        } else if let hostFlag = globals.host, !hostFlag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            targetURL = try HostURLNormalizer.normalize(hostFlag)
        } else if let envHost {
            targetURL = try HostURLNormalizer.normalize(envHost)
        } else {
            // Try discovery first; fall back to prompting or localhost.
            let discovered = (try? await env.discoverer.discover(timeout: 1.5)) ?? []
            if discovered.count == 1, let only = discovered.first, let url = only.baseURL {
                targetURL = url
                if !globals.json {
                    env.output.writeErrorLine("Discovered \(only.name) at \(url.absoluteString)")
                }
            } else if !discovered.isEmpty {
                if !globals.json {
                    env.output.writeErrorLine("Discovered AcidScope instances:")
                    for (index, host) in discovered.enumerated() {
                        env.output.writeErrorLine("  \(index + 1). \(host.name) (\(host.host):\(host.port))")
                    }
                }
                let defaultHost = "\(discovered[0].host):\(discovered[0].port)"
                if let entered = env.inputReader("Enter host [\(defaultHost)]: ") {
                    let trimmed = entered.trimmingCharacters(in: .whitespacesAndNewlines)
                    targetURL = try HostURLNormalizer.normalize(trimmed.isEmpty ? defaultHost : trimmed)
                } else {
                    targetURL = try HostURLNormalizer.normalize(defaultHost)
                }
            } else if let entered = env.inputReader("AcidScope host [http://127.0.0.1:8765]: ") {
                let trimmed = entered.trimmingCharacters(in: .whitespacesAndNewlines)
                targetURL = try HostURLNormalizer.normalize(trimmed.isEmpty ? "http://127.0.0.1:8765" : trimmed)
            } else {
                targetURL = try HostURLNormalizer.normalize("http://127.0.0.1:8765")
            }
        }

        let resolvedPin: String
        if let provided = pin ?? parsedURI?.pin {
            resolvedPin = provided.trimmingCharacters(in: .whitespacesAndNewlines)
        } else if let entered = env.inputReader("Enter 6-digit pairing PIN: ") {
            resolvedPin = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            throw CLIUsageError.message("Pairing PIN is required. Pass --pin <6-digit> or --uri <pairing-uri>.")
        }

        guard resolvedPin.count == 6, resolvedPin.allSatisfy(\.isNumber) else {
            throw ValidationError("PIN must be exactly 6 digits.")
        }

        let clientName = name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? name!.trimmingCharacters(in: .whitespacesAndNewlines)
            : env.defaultClientName()

        let client = env.apiClientFactory(targetURL, nil)
        let response = try await client.pair(PairingRequest(
            pin: resolvedPin,
            clientName: clientName,
            clientType: .cli
        ))

        if let parsedURI, response.serverId != parsedURI.serverId {
            throw CLIUsageError.message(
                "Server ID mismatch: pairing URI expected '\(parsedURI.serverId)', but host responded with '\(response.serverId)'."
            )
        }

        let profileName = globals.profile.flatMap {
            let trimmed = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        } ?? CLIConfigStore.defaultProfileName(
            forHost: targetURL.host ?? "acidscope",
            serverName: response.serverName
        )

        var config = try env.configStore.loadConfig()
        let savedProfile = CLIProfile(
            name: profileName,
            baseURL: targetURL.absoluteString,
            token: response.token,
            serverId: response.serverId,
            serverName: response.serverName,
            clientId: response.clientId,
            pairedAt: Date()
        )
        config.profiles[profileName] = savedProfile
        if setDefault || config.defaultProfile == nil {
            config.defaultProfile = profileName
        }
        try env.configStore.saveConfig(config)

        if globals.json {
            struct PairOutput: Codable, Sendable {
                let profile: String
                let baseURL: String
                let clientId: String
                let serverId: String
                let serverName: String
                let isDefault: Bool
            }
            let out = PairOutput(
                profile: profileName,
                baseURL: targetURL.absoluteString,
                clientId: response.clientId,
                serverId: response.serverId,
                serverName: response.serverName,
                isDefault: config.defaultProfile == profileName
            )
            env.output.writeLine(try CLIFormatter.prettyJSON(out))
        } else {
            let defaultNote = (config.defaultProfile == profileName) ? " (default)" : ""
            env.output.writeLine("Paired with \(response.serverName) as profile '\(profileName)'\(defaultNote).")
            env.output.writeLine("Saved to \(env.configStore.paths.configFile.path)")
        }
    }
}

// MARK: - Profile

public struct ProfileCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "profile",
        abstract: "Manage saved AcidScope connection profiles.",
        subcommands: [
            ProfileListCommand.self,
            ProfileUseCommand.self,
            ProfileRemoveCommand.self
        ],
        defaultSubcommand: ProfileListCommand.self
    )

    public init() {}
}

public struct ProfileListCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "list", abstract: "List saved profiles.")
    @OptionGroup public var globals: GlobalOptions
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let config = try env.configStore.loadConfig()
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(RedactedCLIConfigOutput(from: config)))
        } else {
            env.output.writeLine(CLIFormatter.formatProfiles(config))
        }
    }
}

public struct ProfileUseCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "use", abstract: "Set the default profile.")
    @OptionGroup public var globals: GlobalOptions
    @Argument(help: "Profile name to set as default.")
    public var name: String
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        var config = try env.configStore.loadConfig()
        guard config.profiles[name] != nil else {
            throw CLIConfigError.profileNotFound(name)
        }
        config.defaultProfile = name
        try env.configStore.saveConfig(config)
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(RedactedCLIConfigOutput(from: config)))
        } else {
            env.output.writeLine("Default profile set to '\(name)'.")
        }
    }
}

public struct ProfileRemoveCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "remove", abstract: "Remove a saved profile.")
    @OptionGroup public var globals: GlobalOptions
    @Argument(help: "Profile name to remove.")
    public var name: String
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        var config = try env.configStore.loadConfig()
        guard config.profiles.removeValue(forKey: name) != nil else {
            throw CLIConfigError.profileNotFound(name)
        }
        if config.defaultProfile == name {
            config.defaultProfile = config.profiles.keys.sorted().first
        }
        try env.configStore.saveConfig(config)
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(RedactedCLIConfigOutput(from: config)))
        } else {
            env.output.writeLine("Removed profile '\(name)'.")
        }
    }
}

// MARK: - Status

public struct StatusCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "status",
        abstract: "Show playback, preset, audio, video, and NDI status."
    )

    @OptionGroup public var globals: GlobalOptions
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let snapshot = try await client.getState()
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(snapshot))
        } else {
            env.output.writeLine(CLIFormatter.formatStatus(snapshot))
        }
    }
}

// MARK: - Visualizer

public struct VisualizerCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "visualizer",
        abstract: "Start or stop visualizer outputs.",
        subcommands: [
            VisualizerStartCommand.self,
            VisualizerStopCommand.self
        ]
    )

    public init() {}
}

public struct VisualizerStartCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "start",
        abstract: "Start visualizer output(s) and resume playback."
    )

    @OptionGroup public var globals: GlobalOptions
    @Flag(name: .long, help: "Start local visualizer window output.")
    public var local: Bool = false
    @Flag(name: .long, help: "Start NDI video output.")
    public var ndi: Bool = false

    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let request: VisualizerLifecycleRequest
        if !local && !ndi {
            request = VisualizerLifecycleRequest()
        } else {
            request = VisualizerLifecycleRequest(local: local ? true : nil, ndi: ndi ? true : nil)
        }
        let snapshot = try await client.startVisualizer(request)
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(snapshot))
        } else {
            env.output.writeLine(CLIFormatter.formatStatus(snapshot))
        }
    }
}

public struct VisualizerStopCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "stop",
        abstract: "Stop visualizer output(s) (defaults to all)."
    )

    @OptionGroup public var globals: GlobalOptions
    @Flag(name: .long, help: "Stop local visualizer window output.")
    public var local: Bool = false
    @Flag(name: .long, help: "Stop NDI video output.")
    public var ndi: Bool = false

    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let request: VisualizerLifecycleRequest
        if !local && !ndi {
            request = VisualizerLifecycleRequest()
        } else {
            request = VisualizerLifecycleRequest(local: local ? true : nil, ndi: ndi ? true : nil)
        }
        let snapshot = try await client.stopVisualizer(request)
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(snapshot))
        } else {
            env.output.writeLine(CLIFormatter.formatStatus(snapshot))
        }
    }
}

// MARK: - Preset

public struct PresetCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "preset",
        abstract: "Browse and switch MilkDrop presets.",
        subcommands: [
            PresetListCommand.self,
            PresetNextCommand.self,
            PresetPrevCommand.self,
            PresetRandomCommand.self,
            PresetSelectCommand.self
        ]
    )

    public init() {}
}

public struct PresetListCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "list", abstract: "List or search presets.")
    @OptionGroup public var globals: GlobalOptions
    @Option(name: .long, help: "Filter presets by search text.")
    public var search: String?
    @Flag(name: .long, help: "Only show favorite presets.")
    public var fav: Bool = false
    @Option(name: .long, help: "Filter presets by tag.")
    public var tag: String?
    @Option(name: .long, help: "Filter presets by playlist ID or slug.")
    public var playlist: String?
    @Option(name: .long, help: "Maximum number of presets to return.")
    public var limit: Int?
    @Option(name: .long, help: "Pagination offset.")
    public var offset: Int?

    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let list = try await client.listPresets(
            query: search,
            favoritesOnly: fav ? true : nil,
            tag: tag,
            playlistId: playlist,
            limit: limit,
            offset: offset
        )
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(list))
        } else {
            env.output.writeLine(CLIFormatter.formatPresetList(list))
        }
    }
}

public struct PresetNextCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "next", abstract: "Advance to the next preset.")
    @OptionGroup public var globals: GlobalOptions
    @Flag(name: .long, help: "Use an immediate hard cut instead of a soft crossfade.")
    public var hard: Bool = false
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let snapshot = try await client.nextPreset(PresetStepRequest(transition: hard ? .hard : .soft))
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(snapshot))
        } else {
            env.output.writeLine(CLIFormatter.formatStatus(snapshot))
        }
    }
}

public struct PresetPrevCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "prev", abstract: "Return to the previous preset.")
    @OptionGroup public var globals: GlobalOptions
    @Flag(name: .long, help: "Use an immediate hard cut instead of a soft crossfade.")
    public var hard: Bool = false
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let snapshot = try await client.previousPreset(PresetStepRequest(transition: hard ? .hard : .soft))
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(snapshot))
        } else {
            env.output.writeLine(CLIFormatter.formatStatus(snapshot))
        }
    }
}

public struct PresetRandomCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "random", abstract: "Jump to a random preset.")
    @OptionGroup public var globals: GlobalOptions
    @Flag(name: .long, help: "Restrict selection to favorite presets.")
    public var fav: Bool = false
    @Option(name: .long, help: "Restrict selection to a tag.")
    public var tag: String?
    @Option(name: .long, help: "Restrict selection to a playlist ID or slug.")
    public var playlist: String?
    @Flag(name: .long, help: "Use an immediate hard cut instead of a soft crossfade.")
    public var hard: Bool = false
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let snapshot = try await client.randomPreset(PresetRandomRequest(
            favoritesOnly: fav ? true : nil,
            playlistId: playlist,
            tag: tag,
            transition: hard ? .hard : .soft
        ))
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(snapshot))
        } else {
            env.output.writeLine(CLIFormatter.formatStatus(snapshot))
        }
    }
}

public struct PresetSelectCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "select", abstract: "Select a specific preset by ID or slug.")
    @OptionGroup public var globals: GlobalOptions
    @Argument(help: "Preset ID or slug.")
    public var preset: String
    @Flag(name: .long, help: "Use an immediate hard cut instead of a soft crossfade.")
    public var hard: Bool = false
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let snapshot = try await client.selectPreset(PresetSelectRequest(
            presetId: preset,
            transition: hard ? .hard : .soft
        ))
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(snapshot))
        } else {
            env.output.writeLine(CLIFormatter.formatStatus(snapshot))
        }
    }
}

// MARK: - Playlist

public struct PlaylistCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "playlist",
        abstract: "List and select active playlists.",
        subcommands: [
            PlaylistListCommand.self,
            PlaylistUseCommand.self,
            PlaylistClearCommand.self
        ]
    )

    public init() {}
}

public struct PlaylistListCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "list", abstract: "List custom playlists.")
    @OptionGroup public var globals: GlobalOptions
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let playlists = try await client.listPlaylists()
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(playlists))
        } else {
            let activeId = (try? await client.getState())?.activePlaylistId
            env.output.writeLine(CLIFormatter.formatPlaylists(playlists, activeId: activeId))
        }
    }
}

public struct PlaylistUseCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "use", abstract: "Activate a playlist by ID or slug.")
    @OptionGroup public var globals: GlobalOptions
    @Argument(help: "Playlist ID or slug.")
    public var playlist: String
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let snapshot = try await client.setActivePlaylist(ActivePlaylistSelectRequest(playlistId: playlist))
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(snapshot))
        } else {
            env.output.writeLine(CLIFormatter.formatStatus(snapshot))
        }
    }
}

public struct PlaylistClearCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "clear", abstract: "Clear the active playlist (use all presets).")
    @OptionGroup public var globals: GlobalOptions
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let snapshot = try await client.setActivePlaylist(ActivePlaylistSelectRequest(playlistId: nil))
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(snapshot))
        } else {
            env.output.writeLine(CLIFormatter.formatStatus(snapshot))
        }
    }
}

// MARK: - Tag

public struct TagCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "tag",
        abstract: "Inspect preset tags.",
        subcommands: [TagListCommand.self],
        defaultSubcommand: TagListCommand.self
    )

    public init() {}
}

public struct TagListCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "list", abstract: "List tags and preset counts.")
    @OptionGroup public var globals: GlobalOptions
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let tags = try await client.listTags()
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(tags))
        } else {
            env.output.writeLine(CLIFormatter.formatTags(tags))
        }
    }
}

// MARK: - Playback

public enum OnOffValue: String, ExpressibleByArgument, CaseIterable, Sendable {
    case on
    case off

    public var boolValue: Bool { self == .on }
}

public struct PlaybackCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "playback",
        abstract: "Adjust playback state, lock, shuffle, duration, and beat sensitivity.",
        subcommands: [
            PlaybackPauseCommand.self,
            PlaybackResumeCommand.self,
            PlaybackLockCommand.self,
            PlaybackUnlockCommand.self,
            PlaybackShuffleCommand.self,
            PlaybackDurationCommand.self,
            PlaybackSoftCutCommand.self,
            PlaybackBeatCommand.self
        ]
    )

    public init() {}

    fileprivate static func apply(_ patch: PlaybackPatchRequest, globals: GlobalOptions) async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let updated = try await client.patchPlayback(patch)
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(updated))
        } else {
            env.output.writeLine(CLIFormatter.formatPlayback(updated))
        }
    }
}

public struct PlaybackPauseCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "pause", abstract: "Pause playback.")
    @OptionGroup public var globals: GlobalOptions
    public init() {}
    public mutating func run() async throws {
        try await PlaybackCommand.apply(PlaybackPatchRequest(isPaused: true), globals: globals)
    }
}

public struct PlaybackResumeCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "resume", abstract: "Resume playback.")
    @OptionGroup public var globals: GlobalOptions
    public init() {}
    public mutating func run() async throws {
        try await PlaybackCommand.apply(PlaybackPatchRequest(isPaused: false), globals: globals)
    }
}

public struct PlaybackLockCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "lock", abstract: "Lock the current preset.")
    @OptionGroup public var globals: GlobalOptions
    public init() {}
    public mutating func run() async throws {
        try await PlaybackCommand.apply(PlaybackPatchRequest(isPresetLocked: true), globals: globals)
    }
}

public struct PlaybackUnlockCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "unlock", abstract: "Unlock the current preset.")
    @OptionGroup public var globals: GlobalOptions
    public init() {}
    public mutating func run() async throws {
        try await PlaybackCommand.apply(PlaybackPatchRequest(isPresetLocked: false), globals: globals)
    }
}

public struct PlaybackShuffleCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "shuffle", abstract: "Enable or disable shuffle mode.")
    @OptionGroup public var globals: GlobalOptions
    @Argument(help: "Shuffle state (on or off).")
    public var state: OnOffValue
    public init() {}
    public mutating func run() async throws {
        try await PlaybackCommand.apply(PlaybackPatchRequest(isShuffled: state.boolValue), globals: globals)
    }
}

public struct PlaybackDurationCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "duration", abstract: "Set preset duration in seconds.")
    @OptionGroup public var globals: GlobalOptions
    @Argument(help: "Preset duration in seconds.")
    public var seconds: Double
    public init() {}
    public mutating func run() async throws {
        guard seconds.isFinite && seconds > 0 else {
            throw ValidationError("Duration must be a finite number greater than 0.")
        }
        try await PlaybackCommand.apply(PlaybackPatchRequest(presetDurationSec: seconds), globals: globals)
    }
}

public struct PlaybackSoftCutCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "soft-cut", abstract: "Set soft-cut transition duration in seconds.")
    @OptionGroup public var globals: GlobalOptions
    @Argument(help: "Soft-cut transition duration in seconds.")
    public var seconds: Double
    public init() {}
    public mutating func run() async throws {
        guard seconds.isFinite && seconds >= 0 else {
            throw ValidationError("Soft-cut duration must be a finite number 0 or greater.")
        }
        try await PlaybackCommand.apply(PlaybackPatchRequest(softCutDurationSec: seconds), globals: globals)
    }
}

public struct PlaybackBeatCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "beat", abstract: "Set beat sensitivity multiplier.")
    @OptionGroup public var globals: GlobalOptions
    @Argument(help: "Beat sensitivity multiplier.")
    public var multiplier: Double
    public init() {}
    public mutating func run() async throws {
        guard multiplier.isFinite && multiplier >= 0 else {
            throw ValidationError("Beat sensitivity must be a finite number 0 or greater.")
        }
        try await PlaybackCommand.apply(PlaybackPatchRequest(beatSensitivity: multiplier), globals: globals)
    }
}

// MARK: - Audio

public struct AudioCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "audio",
        abstract: "Control audio reactivity.",
        subcommands: [
            AudioMuteCommand.self,
            AudioUnmuteCommand.self
        ]
    )

    public init() {}
}

public struct AudioMuteCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "mute", abstract: "Mute audio reactivity.")
    @OptionGroup public var globals: GlobalOptions
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let state = try await client.setAudioMuted(AudioMuteRequest(isMuted: true))
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(state))
        } else {
            env.output.writeLine(CLIFormatter.formatAudio(state))
        }
    }
}

public struct AudioUnmuteCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(commandName: "unmute", abstract: "Unmute audio reactivity.")
    @OptionGroup public var globals: GlobalOptions
    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let state = try await client.setAudioMuted(AudioMuteRequest(isMuted: false))
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(state))
        } else {
            env.output.writeLine(CLIFormatter.formatAudio(state))
        }
    }
}

// MARK: - Watch

public struct WatchCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "watch",
        abstract: "Stream live WebSocket events from AcidScope."
    )

    @OptionGroup public var globals: GlobalOptions

    @Flag(name: .long, help: "Subscribe to 15 Hz audio level updates.")
    public var levels: Bool = false

    @Flag(name: .long, help: "Subscribe to 1 Hz render metrics updates.")
    public var metrics: Bool = false

    @Option(name: .long, help: "Stop after receiving N events.")
    public var count: Int?

    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        if let count, count <= 0 {
            throw ValidationError("--count must be greater than 0.")
        }
        let (client, resolved) = try globals.makeClient(env: env)
        let wsURL = try client.webSocketURL()
        let connection = try await env.webSocketTransport.connect(to: wsURL, bearerToken: resolved.bearerToken)

        var received = 0
        do {
            var channels: [WebSocketChannel] = [.state]
            if levels { channels.append(.audioLevels) }
            if metrics { channels.append(.metrics) }
            try await connection.send(.subscribe(channels: channels))

            for try await event in connection.events {
                if globals.json {
                    env.output.writeLine(try CLIFormatter.compactJSON(event))
                } else {
                    env.output.writeLine(CLIFormatter.formatWatchEvent(event))
                }
                received += 1
                if let count, received >= count {
                    break
                }
            }
            await connection.close()
        } catch {
            await connection.close()
            throw error
        }
    }
}

// MARK: - Snapshot

public struct SnapshotCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "snapshot",
        abstract: "Save a JPEG snapshot of the current visual frame."
    )

    @OptionGroup public var globals: GlobalOptions

    @Option(name: .long, help: "Desired image width in pixels (64–1920).")
    public var width: Int = 480

    @Option(name: [.short, .long], help: "Output JPEG file path.")
    public var output: String = "preview.jpg"

    public init() {}

    public mutating func run() async throws {
        guard (64...1920).contains(width) else {
            throw ValidationError("--width must be between 64 and 1920.")
        }
        let env = CLIRuntime.current
        let (client, _) = try globals.makeClient(env: env)
        let data = try await client.fetchSnapshotJPEG(width: width)
        let outputURL = URL(fileURLWithPath: output)
        let parent = outputURL.deletingLastPathComponent()
        if !parent.path.isEmpty {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try data.write(to: outputURL, options: .atomic)
        let result = SnapshotResult(path: outputURL.path, bytes: data.count, width: width)
        if globals.json {
            env.output.writeLine(try CLIFormatter.prettyJSON(result))
        } else {
            env.output.writeLine(CLIFormatter.formatSnapshot(result))
        }
    }
}

// MARK: - Completions

public enum CompletionShell: String, ExpressibleByArgument, CaseIterable, Sendable {
    case zsh
    case bash
    case fish
    case powershell
}

public struct CompletionsCommand: AsyncParsableCommand {
    public static let configuration = CommandConfiguration(
        commandName: "completions",
        abstract: "Generate shell completion scripts (zsh, bash, fish, powershell)."
    )

    @Argument(help: "Target shell (zsh, bash, fish, or powershell).")
    public var shell: CompletionShell

    public init() {}

    public mutating func run() async throws {
        let env = CLIRuntime.current
        let script: String
        switch shell {
        case .zsh:
            script = AcidScopeCommand.completionScript(for: .zsh)
        case .bash:
            script = AcidScopeCommand.completionScript(for: .bash)
        case .fish:
            script = AcidScopeCommand.completionScript(for: .fish)
        case .powershell:
            script = PowerShellCompletions.generate(commandName: "acidscope")
        }
        env.output.write(script.hasSuffix("\n") ? script : script + "\n")
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
