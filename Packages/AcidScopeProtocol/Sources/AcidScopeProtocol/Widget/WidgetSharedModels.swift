import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#if os(macOS)
import Security
#endif

public enum AcidScopeAppGroupConstants {
    public static let stateFileName = "widget-state.json"
    public static let authFileName = "widget-auth.json"
    public static let thumbnailFileName = "widget-thumb.jpg"
    public static let commandsDirectoryName = "widget-commands"
    public static let defaultHostBundleIdentifier = "com.acidscope.mac"
    public static let sharedGroupSuffix = "com.acidscope.shared"
    public static let fallbackGroupIdentifier = "group.com.acidscope.shared"
    public static let widgetKind = "com.acidscope.widget.status"
    public static let openAppURL = URL(string: "acidscope://open")!
    public static let openVisualizerURL = URL(string: "acidscope://visualizer")!

    /// Returns ordered App Group container identifier candidates:
    /// signed entitlements (excluding unexpanded `$(...)` tokens), `<prefix>com.acidscope.shared`,
    /// and `group.com.acidscope.shared`.
    public static func appGroupCandidates(
        entitlementGroups: [String],
        teamIdentifierPrefix: String?
    ) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []

        func appendCandidate(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("$(") else { return }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }

        for group in entitlementGroups {
            appendCandidate(group)
        }

        if let prefix = teamIdentifierPrefix?.trimmingCharacters(in: .whitespacesAndNewlines),
           !prefix.isEmpty,
           !prefix.contains("$(") {
            let normalizedPrefix = prefix.hasSuffix(".") ? prefix : "\(prefix)."
            appendCandidate("\(normalizedPrefix)\(sharedGroupSuffix)")
        }

        appendCandidate(fallbackGroupIdentifier)
        return result
    }

    #if os(macOS)
    public static func currentAppGroupEntitlements() -> [String] {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode else {
            return []
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess, let staticCode else {
            return []
        }
        var infoCF: CFDictionary?
        let status = SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &infoCF
        )
        guard status == errSecSuccess,
              let info = infoCF as? [String: Any],
              let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String] else {
            return []
        }
        return groups
    }

    public static func defaultContainerURL(
        bundle: Bundle = .main,
        fileManager: FileManager = .default
    ) -> URL? {
        let teamPrefix = bundle.object(forInfoDictionaryKey: "TeamIdentifierPrefix") as? String
        let candidates = appGroupCandidates(
            entitlementGroups: currentAppGroupEntitlements(),
            teamIdentifierPrefix: teamPrefix
        )
        for groupID in candidates {
            if let url = fileManager.containerURL(forSecurityApplicationGroupIdentifier: groupID) {
                return url
            }
        }
        return nil
    }
    #endif
}

/// Shared local authentication payload written to `widget-auth.json` in the App Group container.
public struct WidgetAuthConfig: Codable, Equatable, Sendable {
    public let token: String
    public let port: UInt16
    public let updatedAt: Date

    public init(token: String, port: UInt16, updatedAt: Date = Date()) {
        self.token = token
        self.port = port
        self.updatedAt = updatedAt
    }
}

public struct WidgetFavoritePreset: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let slug: String
    public let title: String
    public let author: String?

    public init(id: String, slug: String, title: String, author: String? = nil) {
        self.id = id
        self.slug = slug
        self.title = title
        self.author = author
    }
}

/// Lightweight snapshot persisted to `widget-state.json` for zero-latency WidgetKit rendering.
public struct WidgetSharedState: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var stateRevision: UInt64
    public var updatedAt: Date
    public var isRunning: Bool
    public var hostPID: Int32?
    public var hostBundleIdentifier: String
    public var serverName: String
    public var apiEnabled: Bool
    public var apiPort: UInt16
    public var themeMode: String
    public var appearanceMode: String

    // Preset & playback
    public var currentPresetId: String?
    public var currentPresetTitle: String?
    public var currentPresetAuthor: String?
    public var isCurrentPresetFavorite: Bool
    public var activePlaylistName: String?
    public var isPaused: Bool
    public var isPresetLocked: Bool
    public var isShuffled: Bool

    // Audio
    public var audioSourceName: String
    public var audioSourceType: AudioSourceType
    public var isAudioMuted: Bool
    public var isAudioSilent: Bool

    // Video
    public var isLocalVisualizerEnabled: Bool
    public var isNDIEnabled: Bool
    public var ndiStreamName: String
    public var ndiReceiverCount: Int
    public var ndiPauseWhenNoReceivers: Bool

    // Favorites & thumbnail
    public var favoritePresets: [WidgetFavoritePreset]
    public var hasThumbnail: Bool
    public var thumbnailUpdatedAt: Date?

    public var isNDIStandby: Bool {
        isNDIEnabled && ndiPauseWhenNoReceivers && ndiReceiverCount == 0
    }

    public init(
        schemaVersion: Int = 1,
        stateRevision: UInt64 = 0,
        updatedAt: Date = Date(),
        isRunning: Bool = true,
        hostPID: Int32? = nil,
        hostBundleIdentifier: String = AcidScopeAppGroupConstants.defaultHostBundleIdentifier,
        serverName: String = "AcidScope",
        apiEnabled: Bool = false,
        apiPort: UInt16 = AcidScopeBonjourConstants.defaultPort,
        themeMode: String = "jazz",
        appearanceMode: String = "dark",
        currentPresetId: String? = nil,
        currentPresetTitle: String? = nil,
        currentPresetAuthor: String? = nil,
        isCurrentPresetFavorite: Bool = false,
        activePlaylistName: String? = nil,
        isPaused: Bool = false,
        isPresetLocked: Bool = false,
        isShuffled: Bool = false,
        audioSourceName: String = "System Audio",
        audioSourceType: AudioSourceType = .systemTap,
        isAudioMuted: Bool = false,
        isAudioSilent: Bool = false,
        isLocalVisualizerEnabled: Bool = false,
        isNDIEnabled: Bool = false,
        ndiStreamName: String = "AcidScope",
        ndiReceiverCount: Int = 0,
        ndiPauseWhenNoReceivers: Bool = true,
        favoritePresets: [WidgetFavoritePreset] = [],
        hasThumbnail: Bool = false,
        thumbnailUpdatedAt: Date? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.stateRevision = stateRevision
        self.updatedAt = updatedAt
        self.isRunning = isRunning
        self.hostPID = hostPID
        self.hostBundleIdentifier = hostBundleIdentifier
        self.serverName = serverName
        self.apiEnabled = apiEnabled
        self.apiPort = apiPort
        self.themeMode = themeMode
        self.appearanceMode = appearanceMode
        self.currentPresetId = currentPresetId
        self.currentPresetTitle = currentPresetTitle
        self.currentPresetAuthor = currentPresetAuthor
        self.isCurrentPresetFavorite = isCurrentPresetFavorite
        self.activePlaylistName = activePlaylistName
        self.isPaused = isPaused
        self.isPresetLocked = isPresetLocked
        self.isShuffled = isShuffled
        self.audioSourceName = audioSourceName
        self.audioSourceType = audioSourceType
        self.isAudioMuted = isAudioMuted
        self.isAudioSilent = isAudioSilent
        self.isLocalVisualizerEnabled = isLocalVisualizerEnabled
        self.isNDIEnabled = isNDIEnabled
        self.ndiStreamName = ndiStreamName
        self.ndiReceiverCount = ndiReceiverCount
        self.ndiPauseWhenNoReceivers = ndiPauseWhenNoReceivers
        self.favoritePresets = Array(favoritePresets.prefix(4))
        self.hasThumbnail = hasThumbnail
        self.thumbnailUpdatedAt = thumbnailUpdatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case stateRevision
        case updatedAt
        case isRunning
        case hostPID
        case hostBundleIdentifier
        case serverName
        case apiEnabled
        case apiPort
        case themeMode
        case appearanceMode
        case currentPresetId
        case currentPresetTitle
        case currentPresetAuthor
        case isCurrentPresetFavorite
        case activePlaylistName
        case isPaused
        case isPresetLocked
        case isShuffled
        case audioSourceName
        case audioSourceType
        case isAudioMuted
        case isAudioSilent
        case isLocalVisualizerEnabled
        case isNDIEnabled
        case ndiStreamName
        case ndiReceiverCount
        case ndiPauseWhenNoReceivers
        case favoritePresets
        case hasThumbnail
        case thumbnailUpdatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.stateRevision = try container.decodeIfPresent(UInt64.self, forKey: .stateRevision) ?? 0
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        self.isRunning = try container.decodeIfPresent(Bool.self, forKey: .isRunning) ?? false
        self.hostPID = try container.decodeIfPresent(Int32.self, forKey: .hostPID)
        self.hostBundleIdentifier = try container.decodeIfPresent(String.self, forKey: .hostBundleIdentifier)
            ?? AcidScopeAppGroupConstants.defaultHostBundleIdentifier
        self.serverName = try container.decodeIfPresent(String.self, forKey: .serverName) ?? "AcidScope"
        self.apiEnabled = try container.decodeIfPresent(Bool.self, forKey: .apiEnabled) ?? false
        self.apiPort = try container.decodeIfPresent(UInt16.self, forKey: .apiPort) ?? AcidScopeBonjourConstants.defaultPort
        self.themeMode = try container.decodeIfPresent(String.self, forKey: .themeMode) ?? "jazz"
        self.appearanceMode = try container.decodeIfPresent(String.self, forKey: .appearanceMode) ?? "dark"
        self.currentPresetId = try container.decodeIfPresent(String.self, forKey: .currentPresetId)
        self.currentPresetTitle = try container.decodeIfPresent(String.self, forKey: .currentPresetTitle)
        self.currentPresetAuthor = try container.decodeIfPresent(String.self, forKey: .currentPresetAuthor)
        self.isCurrentPresetFavorite = try container.decodeIfPresent(Bool.self, forKey: .isCurrentPresetFavorite) ?? false
        self.activePlaylistName = try container.decodeIfPresent(String.self, forKey: .activePlaylistName)
        self.isPaused = try container.decodeIfPresent(Bool.self, forKey: .isPaused) ?? false
        self.isPresetLocked = try container.decodeIfPresent(Bool.self, forKey: .isPresetLocked) ?? false
        self.isShuffled = try container.decodeIfPresent(Bool.self, forKey: .isShuffled) ?? false
        self.audioSourceName = try container.decodeIfPresent(String.self, forKey: .audioSourceName) ?? "System Audio"
        self.audioSourceType = try container.decodeIfPresent(AudioSourceType.self, forKey: .audioSourceType) ?? .systemTap
        self.isAudioMuted = try container.decodeIfPresent(Bool.self, forKey: .isAudioMuted) ?? false
        self.isAudioSilent = try container.decodeIfPresent(Bool.self, forKey: .isAudioSilent) ?? false
        self.isLocalVisualizerEnabled = try container.decodeIfPresent(Bool.self, forKey: .isLocalVisualizerEnabled) ?? false
        self.isNDIEnabled = try container.decodeIfPresent(Bool.self, forKey: .isNDIEnabled) ?? false
        self.ndiStreamName = try container.decodeIfPresent(String.self, forKey: .ndiStreamName) ?? "AcidScope"
        self.ndiReceiverCount = try container.decodeIfPresent(Int.self, forKey: .ndiReceiverCount) ?? 0
        self.ndiPauseWhenNoReceivers = try container.decodeIfPresent(Bool.self, forKey: .ndiPauseWhenNoReceivers) ?? true
        let decodedFavorites = try container.decodeIfPresent([WidgetFavoritePreset].self, forKey: .favoritePresets) ?? []
        self.favoritePresets = Array(decodedFavorites.prefix(4))
        self.hasThumbnail = try container.decodeIfPresent(Bool.self, forKey: .hasThumbnail) ?? false
        self.thumbnailUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .thumbnailUpdatedAt)
    }

    public static let placeholder = WidgetSharedState(
        schemaVersion: 1,
        stateRevision: 1,
        updatedAt: Date(timeIntervalSince1970: 1_734_738_000),
        isRunning: true,
        hostPID: nil,
        hostBundleIdentifier: AcidScopeAppGroupConstants.defaultHostBundleIdentifier,
        serverName: "Studio Mac — AcidScope",
        apiEnabled: true,
        apiPort: AcidScopeBonjourConstants.defaultPort,
        themeMode: "jazz",
        appearanceMode: "dark",
        currentPresetId: "neon-oscilloscope",
        currentPresetTitle: "Neon Oscilloscope",
        currentPresetAuthor: "AcidScope",
        isCurrentPresetFavorite: true,
        activePlaylistName: "Late Night",
        isPaused: false,
        isPresetLocked: false,
        isShuffled: true,
        audioSourceName: "System Audio",
        audioSourceType: .systemTap,
        isAudioMuted: false,
        isAudioSilent: false,
        isLocalVisualizerEnabled: true,
        isNDIEnabled: true,
        ndiStreamName: "AcidScope",
        ndiReceiverCount: 1,
        ndiPauseWhenNoReceivers: true,
        favoritePresets: [
            WidgetFavoritePreset(id: "fav-1", slug: "neon-oscilloscope", title: "Neon Oscilloscope", author: "AcidScope"),
            WidgetFavoritePreset(id: "fav-2", slug: "cyber-grid-horizon", title: "Cyber Grid Horizon", author: "AcidScope"),
            WidgetFavoritePreset(id: "fav-3", slug: "phosphor-tunnel", title: "Phosphor Tunnel", author: "AcidScope"),
            WidgetFavoritePreset(id: "fav-4", slug: "acid-plasma-vortex", title: "Acid Plasma Vortex", author: "AcidScope")
        ],
        hasThumbnail: false,
        thumbnailUpdatedAt: nil
    )
}

public enum WidgetCommandAction: String, Codable, Equatable, Sendable {
    case nextPreset
    case previousPreset
    case randomPreset
    case toggleLock
    case setLock
    case toggleNDI
    case setNDI
    case toggleVisualizer
    case setVisualizer
    case toggleMute
    case setMute
    case selectPreset
}

/// Fallback file-based command written into `widget-commands/` when the loopback HTTP API is unavailable.
public struct WidgetCommand: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let createdAt: Date
    public let action: WidgetCommandAction
    public let presetId: String?
    public let boolValue: Bool?
    public let transition: TransitionType?

    public init(
        id: String = UUID().uuidString.lowercased(),
        createdAt: Date = Date(),
        action: WidgetCommandAction,
        presetId: String? = nil,
        boolValue: Bool? = nil,
        transition: TransitionType? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.action = action
        self.presetId = presetId
        self.boolValue = boolValue
        self.transition = transition
    }
}

/// Atomic file I/O helper for reading and writing shared widget state, auth config, thumbnails, and command files.
public struct WidgetAppGroupStorage: Sendable {
    public let containerURL: URL

    public var stateURL: URL {
        containerURL.appendingPathComponent(AcidScopeAppGroupConstants.stateFileName, isDirectory: false)
    }

    public var authURL: URL {
        containerURL.appendingPathComponent(AcidScopeAppGroupConstants.authFileName, isDirectory: false)
    }

    public var thumbnailURL: URL {
        containerURL.appendingPathComponent(AcidScopeAppGroupConstants.thumbnailFileName, isDirectory: false)
    }

    public var commandsDirectoryURL: URL {
        containerURL.appendingPathComponent(AcidScopeAppGroupConstants.commandsDirectoryName, isDirectory: true)
    }

    public init(containerURL: URL) {
        self.containerURL = containerURL
    }

    public func readState() -> WidgetSharedState? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try? AcidScopeJSONCodec.makeDecoder().decode(WidgetSharedState.self, from: data)
    }

    public func writeState(_ state: WidgetSharedState) throws {
        try ensureDirectory(containerURL, permissions: 0o700)
        let data = try AcidScopeJSONCodec.makeEncoder().encode(state)
        try Self.writeFileAtomically(data: data, to: stateURL, permissions: 0o600)
    }

    public func readAuth() -> WidgetAuthConfig? {
        guard let data = try? Data(contentsOf: authURL) else { return nil }
        return try? AcidScopeJSONCodec.makeDecoder().decode(WidgetAuthConfig.self, from: data)
    }

    public func writeAuth(_ auth: WidgetAuthConfig) throws {
        try ensureDirectory(containerURL, permissions: 0o700)
        let data = try AcidScopeJSONCodec.makeEncoder().encode(auth)
        try Self.writeFileAtomically(data: data, to: authURL, permissions: 0o600)
    }

    public func writeThumbnail(_ jpegData: Data) throws {
        try ensureDirectory(containerURL, permissions: 0o700)
        try Self.writeFileAtomically(data: jpegData, to: thumbnailURL, permissions: 0o600)
    }

    @discardableResult
    public func enqueueCommand(_ command: WidgetCommand) throws -> URL {
        try ensureDirectory(containerURL, permissions: 0o700)
        try ensureDirectory(commandsDirectoryURL, permissions: 0o700)
        let epochMs = UInt64(max(0, (command.createdAt.timeIntervalSince1970 * 1000.0).rounded()))
        let sanitizedId = command.id.replacingOccurrences(of: "/", with: "-")
        let fileName = String(format: "cmd-%013llu-%@.json", epochMs, sanitizedId)
        let targetURL = commandsDirectoryURL.appendingPathComponent(fileName, isDirectory: false)
        let data = try AcidScopeJSONCodec.makeEncoder().encode(command)
        try Self.writeFileAtomically(data: data, to: targetURL, permissions: 0o600)
        return targetURL
    }

    public func drainCommands(maxAge: TimeInterval = 30.0, now: Date = Date()) -> [WidgetCommand] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: commandsDirectoryURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let jsonFiles = entries
            .filter { $0.pathExtension.lowercased() == "json" && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        let decoder = AcidScopeJSONCodec.makeDecoder()
        var commands: [WidgetCommand] = []
        commands.reserveCapacity(jsonFiles.count)

        for fileURL in jsonFiles {
            let data = try? Data(contentsOf: fileURL)
            try? fm.removeItem(at: fileURL)
            guard let data,
                  let command = try? decoder.decode(WidgetCommand.self, from: data) else {
                continue
            }
            if maxAge > 0 && now.timeIntervalSince(command.createdAt) > maxAge {
                continue
            }
            commands.append(command)
        }

        return commands
    }

    private func ensureDirectory(_ url: URL, permissions: Int) throws {
        let fm = FileManager.default
        #if os(Windows)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        #else
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: permissions])
        try? fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        #endif
    }

    public static func writeFileAtomically(data: Data, to url: URL, permissions: Int) throws {
        #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        var moved = false
        defer {
            if !moved {
                try? fm.removeItem(at: tempURL)
            }
        }
        try data.write(to: tempURL, options: [])
        try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: tempURL.path)
        let renameStatus: Int32 = tempURL.withUnsafeFileSystemRepresentation { srcPath in
            url.withUnsafeFileSystemRepresentation { dstPath in
                guard let srcPath, let dstPath else {
                    errno = EINVAL
                    return -1
                }
                return rename(srcPath, dstPath)
            }
        }
        if renameStatus != 0 {
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(errno),
                userInfo: [NSFilePathErrorKey: url.path]
            )
        }
        moved = true
        try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        #else
        try data.write(to: url, options: [.atomic])
        #endif
    }
}
