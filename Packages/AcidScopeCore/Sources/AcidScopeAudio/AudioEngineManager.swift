import AcidScopeProtocol
import Foundation
import Synchronization

/// Owns the lock-free audio ring buffer, `AudioRouter`, and active audio capture sources.
/// Guarantees the previous source is torn down cleanly before starting a new source.
public final class AudioEngineManager: @unchecked Sendable {
    public let ringBuffer: LockFreeAudioRingBuffer
    public let router: AudioRouter
    public let inputSource: CoreAudioInputSource
    public let processTapSource: ProcessTapSource

    private let activeSourceBox = Mutex<ActiveAudioSource>(
        ActiveAudioSource(type: .inputDevice, displayName: "Stopped")
    )

    public var onInputDevicesChanged: (@Sendable ([AudioInputDevice]) -> Void)? {
        get { inputSource.onDevicesChanged }
        set { inputSource.onDevicesChanged = newValue }
    }

    public var onRunningAppsChanged: (@Sendable ([RunningAudioApp]) -> Void)? {
        get { processTapSource.onRunningAppsChanged }
        set { processTapSource.onRunningAppsChanged = newValue }
    }

    public var onPermissionStatusChanged: (@Sendable (AudioPermissionStatus) -> Void)? {
        get { processTapSource.onPermissionStatusChanged }
        set { processTapSource.onPermissionStatusChanged = newValue }
    }

    public var onTargetProcessExited: (@Sendable (String) -> Void)?
    public var onSampleRateChanged: (@Sendable (Double) -> Void)?

    public init(
        ringBuffer: LockFreeAudioRingBuffer = LockFreeAudioRingBuffer(capacityFrames: 16_384),
        router: AudioRouter = AudioRouter()
    ) {
        self.ringBuffer = ringBuffer
        self.router = router
        self.inputSource = CoreAudioInputSource(ringBuffer: ringBuffer)
        self.processTapSource = ProcessTapSource(ringBuffer: ringBuffer)

        self.processTapSource.onTargetProcessExited = { [weak self] appName in
            guard let self else { return }
            self.activeSourceBox.withLock {
                $0 = ActiveAudioSource(type: .inputDevice, displayName: "Stopped")
            }
            self.onTargetProcessExited?(appName)
        }

        self.processTapSource.onSampleRateChanged = { [weak self] newRate in
            guard let self else { return }
            self.activeSourceBox.withLock { source in
                guard source.type == .systemTap || source.type == .appTap else { return }
                source = ActiveAudioSource(
                    type: source.type,
                    identifier: source.identifier,
                    displayName: source.displayName,
                    channelOffset: source.channelOffset,
                    sampleRate: newRate,
                    channels: source.channels,
                    ndiConnectionState: source.ndiConnectionState
                )
            }
            self.onSampleRateChanged?(newRate)
        }
    }

    public var activeSource: ActiveAudioSource {
        activeSourceBox.withLock { $0 }
    }

    public var permissionStatus: AudioPermissionStatus {
        processTapSource.currentPermissionStatus
    }

    public func availableInputDevices() -> [AudioInputDevice] {
        CoreAudioInputSource.enumerateInputDevices()
    }

    public func availableRunningApps() -> [RunningAudioApp] {
        ProcessTapSource.enumerateRunningAudioApps()
    }

    public func selectSystemTap() throws -> ActiveAudioSource {
        stopAll()
        ringBuffer.reset()
        try processTapSource.startSystemTapSync()
        let source = ActiveAudioSource(
            type: .systemTap,
            identifier: nil,
            displayName: "System Audio",
            channelOffset: 0,
            sampleRate: processTapSource.activeSampleRate,
            channels: 2
        )
        activeSourceBox.withLock { $0 = source }
        return source
    }

    public func selectAppTap(bundleIdOrPid: String, displayName: String? = nil) throws -> ActiveAudioSource {
        stopAll()
        ringBuffer.reset()
        try processTapSource.startAppTapSync(bundleIdOrPid: bundleIdOrPid)
        let resolvedName = displayName
            ?? availableRunningApps().first(where: { $0.bundleId == bundleIdOrPid || String($0.pid) == bundleIdOrPid })?.name
            ?? bundleIdOrPid
        let source = ActiveAudioSource(
            type: .appTap,
            identifier: bundleIdOrPid,
            displayName: resolvedName,
            channelOffset: 0,
            sampleRate: processTapSource.activeSampleRate,
            channels: 2
        )
        activeSourceBox.withLock { $0 = source }
        return source
    }

    public func selectInputDevice(uid: String?, channelOffset: Int = 0) throws -> ActiveAudioSource {
        stopAll()
        ringBuffer.reset()
        try inputSource.start(deviceUID: uid, channelOffset: channelOffset)

        let devices = availableInputDevices()
        let matched = devices.first { $0.uid == uid } ?? devices.first { $0.isDefault }
        let source = ActiveAudioSource(
            type: .inputDevice,
            identifier: matched?.uid ?? uid,
            displayName: matched?.name ?? "Default Input",
            channelOffset: channelOffset,
            sampleRate: inputSource.activeSampleRate,
            channels: 2
        )
        activeSourceBox.withLock { $0 = source }
        return source
    }

    public func updateSettings(_ settings: AudioSettings) {
        router.settings = settings
    }

    public func stopAll() {
        inputSource.stop()
        processTapSource.stopSync()
        activeSourceBox.withLock {
            $0 = ActiveAudioSource(type: .inputDevice, displayName: "Stopped")
        }
    }
}
