import AcidScopeProtocol
import Foundation
import Synchronization

/// Owns the lock-free audio ring buffer, `AudioRouter`, and active audio capture sources.
/// Guarantees the previous source is torn down cleanly before starting a new source.
public final class AudioEngineManager: @unchecked Sendable {
    public let ringBuffer: LockFreeAudioRingBuffer
    public let router: AudioRouter
    public let inputSource: CoreAudioInputSource
    public let systemAudioProvider: any SystemAudioCaptureProvider

    private struct Callbacks: Sendable {
        var onTargetProcessExited: (@Sendable (String) -> Void)?
        var onSampleRateChanged: (@Sendable (Double) -> Void)?
        var onActiveInputDeviceDisconnected: (@Sendable (String) -> Void)?
    }

    private let lifecycleLock = Mutex<Void>(())
    private let callbacksBox = Mutex<Callbacks>(Callbacks())
    private let activeSourceBox = Mutex<ActiveAudioSource>(
        ActiveAudioSource(type: .inputDevice, displayName: "Stopped")
    )

    public var onInputDevicesChanged: (@Sendable ([AudioInputDevice]) -> Void)? {
        get { inputSource.onDevicesChanged }
        set { inputSource.onDevicesChanged = newValue }
    }

    public var onRunningAppsChanged: (@Sendable ([RunningAudioApp]) -> Void)? {
        get { systemAudioProvider.onRunningAppsChanged }
        set { systemAudioProvider.onRunningAppsChanged = newValue }
    }

    public var onPermissionStatusChanged: (@Sendable (AudioPermissionStatus) -> Void)? {
        get { systemAudioProvider.onPermissionStatusChanged }
        set { systemAudioProvider.onPermissionStatusChanged = newValue }
    }

    public var onTargetProcessExited: (@Sendable (String) -> Void)? {
        get { callbacksBox.withLock { $0.onTargetProcessExited } }
        set { callbacksBox.withLock { $0.onTargetProcessExited = newValue } }
    }

    public var onSampleRateChanged: (@Sendable (Double) -> Void)? {
        get { callbacksBox.withLock { $0.onSampleRateChanged } }
        set { callbacksBox.withLock { $0.onSampleRateChanged = newValue } }
    }

    public var onActiveInputDeviceDisconnected: (@Sendable (String) -> Void)? {
        get { callbacksBox.withLock { $0.onActiveInputDeviceDisconnected } }
        set { callbacksBox.withLock { $0.onActiveInputDeviceDisconnected = newValue } }
    }

    public init(
        ringBuffer: LockFreeAudioRingBuffer = LockFreeAudioRingBuffer(capacityFrames: 16_384),
        router: AudioRouter = AudioRouter(),
        systemAudioProvider: (any SystemAudioCaptureProvider)? = nil
    ) {
        self.ringBuffer = ringBuffer
        self.router = router
        self.inputSource = CoreAudioInputSource(ringBuffer: ringBuffer)
        let provider = systemAudioProvider ?? ProcessTapSource(ringBuffer: ringBuffer)
        self.systemAudioProvider = provider

        provider.onTargetProcessExited = { [weak self] appName in
            guard let self else { return }
            self.activeSourceBox.withLock {
                $0 = ActiveAudioSource(type: .inputDevice, displayName: "Stopped")
            }
            let callback = self.callbacksBox.withLock { $0.onTargetProcessExited }
            callback?(appName)
        }

        provider.onSampleRateChanged = { [weak self] newRate in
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
            let callback = self.callbacksBox.withLock { $0.onSampleRateChanged }
            callback?(newRate)
        }

        self.inputSource.onSampleRateChanged = { [weak self] newRate in
            guard let self else { return }
            self.activeSourceBox.withLock { source in
                guard source.type == .inputDevice else { return }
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
            let callback = self.callbacksBox.withLock { $0.onSampleRateChanged }
            callback?(newRate)
        }

        self.inputSource.onActiveDeviceDisconnected = { [weak self] deviceName in
            guard let self else { return }
            self.activeSourceBox.withLock { source in
                guard source.type == .inputDevice else { return }
                source = ActiveAudioSource(type: .inputDevice, displayName: "Stopped")
            }
            let callback = self.callbacksBox.withLock { $0.onActiveInputDeviceDisconnected }
            callback?(deviceName)
        }
    }

    public var activeSource: ActiveAudioSource {
        activeSourceBox.withLock { $0 }
    }

    public var permissionStatus: AudioPermissionStatus {
        systemAudioProvider.currentPermissionStatus
    }

    public func availableInputDevices() -> [AudioInputDevice] {
        CoreAudioInputSource.enumerateInputDevices()
    }

    public func availableRunningApps() -> [RunningAudioApp] {
        systemAudioProvider.enumerateRunningAudioApps()
    }

    public func selectSystemTap() throws -> ActiveAudioSource {
        try lifecycleLock.withLock { _ in
            stopAllLocked()
            ringBuffer.requestReset()
            try systemAudioProvider.startSystemTapSync()
            let source = ActiveAudioSource(
                type: .systemTap,
                identifier: nil,
                displayName: "System Audio",
                channelOffset: 0,
                sampleRate: systemAudioProvider.activeSampleRate,
                channels: 2
            )
            activeSourceBox.withLock { $0 = source }
            return source
        }
    }

    public func selectAppTap(bundleIdOrPid: String, displayName: String? = nil) throws -> ActiveAudioSource {
        try lifecycleLock.withLock { _ in
            stopAllLocked()
            ringBuffer.requestReset()
            try systemAudioProvider.startAppTapSync(bundleIdOrPid: bundleIdOrPid)
            let resolvedName = displayName
                ?? availableRunningApps().first(where: { $0.bundleId == bundleIdOrPid || String($0.pid) == bundleIdOrPid })?.name
                ?? bundleIdOrPid
            let source = ActiveAudioSource(
                type: .appTap,
                identifier: bundleIdOrPid,
                displayName: resolvedName,
                channelOffset: 0,
                sampleRate: systemAudioProvider.activeSampleRate,
                channels: 2
            )
            activeSourceBox.withLock { $0 = source }
            return source
        }
    }

    public func selectInputDevice(uid: String?, channelOffset: Int = 0) throws -> ActiveAudioSource {
        try lifecycleLock.withLock { _ in
            stopAllLocked()
            ringBuffer.requestReset()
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
    }

    public func updateSettings(_ settings: AudioSettings) {
        router.settings = settings
    }

    public func stopAll() {
        lifecycleLock.withLock { _ in
            stopAllLocked()
        }
    }

    private func stopAllLocked() {
        inputSource.stop()
        systemAudioProvider.stopSync()
        activeSourceBox.withLock {
            $0 = ActiveAudioSource(type: .inputDevice, displayName: "Stopped")
        }
    }
}
