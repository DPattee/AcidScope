import AcidScopeProtocol
import Foundation

/// Abstraction isolating system/app audio capture (Profile A: Core Audio Process Tap vs. Profile B: ScreenCaptureKit).
public protocol SystemAudioCaptureProvider: AnyObject, Sendable {
    var isAvailable: Bool { get }
    var isRunning: Bool { get }
    var activeSampleRate: Double { get }
    var currentPermissionStatus: AudioPermissionStatus { get }
    var permissionStatus: AudioPermissionStatus { get async }

    var onRunningAppsChanged: (@Sendable ([RunningAudioApp]) -> Void)? { get set }
    var onPermissionStatusChanged: (@Sendable (AudioPermissionStatus) -> Void)? { get set }
    var onTargetProcessExited: (@Sendable (String) -> Void)? { get set }
    var onSampleRateChanged: (@Sendable (Double) -> Void)? { get set }

    func enumerateRunningAudioApps() -> [RunningAudioApp]
    func listRunningAudioApps() async -> [RunningAudioApp]

    func startSystemTapSync() throws
    func startAppTapSync(bundleIdOrPid: String) throws
    func stopSync()

    func startSystemTap() async throws
    func startAppTap(bundleIdOrPid: String) async throws
    func stop() async
}
