import AcidScopeProtocol
import Foundation

/// Abstraction isolating system/app audio capture (Profile A: Core Audio Process Tap vs. Profile B: ScreenCaptureKit).
public protocol SystemAudioCaptureProvider: Sendable {
    var isAvailable: Bool { get }
    var permissionStatus: AudioPermissionStatus { get async }
    func listRunningAudioApps() async -> [RunningAudioApp]
    func startSystemTap() async throws
    func startAppTap(bundleIdOrPid: String) async throws
    func stop() async
}
