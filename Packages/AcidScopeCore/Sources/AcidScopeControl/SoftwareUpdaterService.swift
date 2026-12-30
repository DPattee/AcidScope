import Foundation

/// Parsed and validated Sparkle update configuration from a bundle's `Info.plist`.
public struct SoftwareUpdateConfiguration: Equatable, Sendable {
    public let feedURL: URL?
    public let feedURLString: String?
    public let publicEDKey: String?
    public let automaticChecksDefault: Bool
    public let isValid: Bool
    public let validationError: String?

    public init(
        feedURL: URL?,
        feedURLString: String?,
        publicEDKey: String?,
        automaticChecksDefault: Bool,
        isValid: Bool,
        validationError: String?
    ) {
        self.feedURL = feedURL
        self.feedURLString = feedURLString
        self.publicEDKey = publicEDKey
        self.automaticChecksDefault = automaticChecksDefault
        self.isValid = isValid
        self.validationError = validationError
    }

    public static func from(
        infoDictionary: [String: Any]?,
        feedURLOverride: String? = nil
    ) -> SoftwareUpdateConfiguration {
        let info = infoDictionary ?? [:]

        let automaticChecksDefault: Bool
        if let value = info["SUEnableAutomaticChecks"] as? Bool {
            automaticChecksDefault = value
        } else if let number = info["SUEnableAutomaticChecks"] as? NSNumber {
            automaticChecksDefault = number.boolValue
        } else {
            automaticChecksDefault = true
        }

        let trimmedOverride = feedURLOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawFeedURL: String?
        if let trimmedOverride, !trimmedOverride.isEmpty {
            rawFeedURL = trimmedOverride
        } else {
            let plistFeed = (info["SUFeedURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            rawFeedURL = (plistFeed?.isEmpty == false) ? plistFeed : nil
        }

        var errors: [String] = []
        var validatedURL: URL?

        if let rawFeedURL {
            if let url = URL(string: rawFeedURL, encodingInvalidCharacters: false),
               let scheme = url.scheme?.lowercased(),
               let host = url.host?.lowercased(),
               !host.isEmpty {
                if scheme == "https" {
                    validatedURL = url
                } else if scheme == "http" && Self.isLoopbackHost(host) {
                    validatedURL = url
                } else {
                    errors.append("Update feed URL must use HTTPS (or loopback HTTP for local testing).")
                }
            } else {
                errors.append("Update feed URL is malformed.")
            }
        } else {
            errors.append("SUFeedURL is not configured.")
        }

        let rawPublicKey = (info["SUPublicEDKey"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedKey = (rawPublicKey?.isEmpty == false) ? rawPublicKey : nil
        var validatedKey: String?

        if let normalizedKey {
            if let decoded = Data(base64Encoded: normalizedKey), decoded.count == 32 {
                validatedKey = normalizedKey
            } else {
                errors.append("SUPublicEDKey must be a valid 32-byte Base64 Ed25519 public key.")
            }
        } else {
            errors.append("SUPublicEDKey is not configured.")
        }

        let validationError = errors.isEmpty ? nil : errors.joined(separator: " ")
        let isValid = validatedURL != nil && validatedKey != nil && validationError == nil

        return SoftwareUpdateConfiguration(
            feedURL: validatedURL,
            feedURLString: rawFeedURL,
            publicEDKey: validatedKey,
            automaticChecksDefault: automaticChecksDefault,
            isValid: isValid,
            validationError: validationError
        )
    }

    private static func isLoopbackHost(_ host: String) -> Bool {
        let unwrapped = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return unwrapped == "127.0.0.1" || unwrapped == "localhost" || unwrapped == "::1"
    }
}

/// Snapshot of the software updater's current state exposed by `AcidScopeAppController`.
public struct SoftwareUpdaterState: Equatable, Sendable {
    public var isAvailable: Bool
    public var isConfigured: Bool
    public var canCheckForUpdates: Bool
    public var automaticallyChecksForUpdates: Bool
    public var automaticallyDownloadsUpdates: Bool
    public var lastUpdateCheckDate: Date?
    public var feedURLString: String?
    public var statusError: String?

    public init(
        isAvailable: Bool,
        isConfigured: Bool,
        canCheckForUpdates: Bool,
        automaticallyChecksForUpdates: Bool,
        automaticallyDownloadsUpdates: Bool,
        lastUpdateCheckDate: Date?,
        feedURLString: String?,
        statusError: String?
    ) {
        self.isAvailable = isAvailable
        self.isConfigured = isConfigured
        self.canCheckForUpdates = canCheckForUpdates
        self.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        self.automaticallyDownloadsUpdates = automaticallyDownloadsUpdates
        self.lastUpdateCheckDate = lastUpdateCheckDate
        self.feedURLString = feedURLString
        self.statusError = statusError
    }

    public static let unavailable = SoftwareUpdaterState(
        isAvailable: false,
        isConfigured: false,
        canCheckForUpdates: false,
        automaticallyChecksForUpdates: false,
        automaticallyDownloadsUpdates: false,
        lastUpdateCheckDate: nil,
        feedURLString: nil,
        statusError: nil
    )
}

/// Abstracts Sparkle 2 so `AcidScopeCore` has no direct Sparkle dependency and remains clean for MAS builds and tests.
@MainActor
public protocol SoftwareUpdaterProvider: AnyObject {
    var state: SoftwareUpdaterState { get }
    var onStateChanged: (@MainActor (SoftwareUpdaterState) -> Void)? { get set }
    func start()
    func checkForUpdates()
    func setAutomaticallyChecksForUpdates(_ enabled: Bool)
    func setAutomaticallyDownloadsUpdates(_ enabled: Bool)
}

/// Default no-op provider used in SwiftPM tests and Profile B / Mac App Store builds.
@MainActor
public final class NoOpSoftwareUpdaterProvider: SoftwareUpdaterProvider {
    public var state: SoftwareUpdaterState { .unavailable }
    public var onStateChanged: (@MainActor (SoftwareUpdaterState) -> Void)?

    public init() {}

    public func start() {}
    public func checkForUpdates() {}
    public func setAutomaticallyChecksForUpdates(_ enabled: Bool) {}
    public func setAutomaticallyDownloadsUpdates(_ enabled: Bool) {}
}
