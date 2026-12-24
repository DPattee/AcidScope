import Foundation
import ServiceManagement

/// Normalized representation of `SMAppService.Status` for macOS Launch at Login.
public enum LaunchAtLoginStatus: String, Equatable, Sendable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound

    public var isEnabled: Bool {
        switch self {
        case .enabled, .requiresApproval:
            return true
        case .notRegistered, .notFound:
            return false
        }
    }

    public var statusSummary: String {
        switch self {
        case .enabled:
            return "AcidScope will start automatically when you log in."
        case .requiresApproval:
            return "Approval required in System Settings → General → Login Items & Extensions."
        case .notRegistered:
            return "Start AcidScope automatically when you log in to macOS."
        case .notFound:
            return "Available when running from the AcidScope.app bundle."
        }
    }
}

/// Abstracts `SMAppService.mainApp` so `AcidScopeAppController` can be unit-tested without mutating OS login items.
public protocol LaunchAtLoginProvider: Sendable {
    func status() -> LaunchAtLoginStatus
    func register() throws
    func unregister() throws
    @MainActor func openSystemSettings()
}

/// Production Launch at Login provider backed by `SMAppService.mainApp`.
public struct SystemLaunchAtLoginProvider: LaunchAtLoginProvider {
    public init() {}

    public func status() -> LaunchAtLoginStatus {
        switch SMAppService.mainApp.status {
        case .notRegistered:
            return .notRegistered
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .notFound
        @unknown default:
            return .notFound
        }
    }

    public func register() throws {
        try SMAppService.mainApp.register()
    }

    public func unregister() throws {
        try SMAppService.mainApp.unregister()
    }

    @MainActor
    public func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
