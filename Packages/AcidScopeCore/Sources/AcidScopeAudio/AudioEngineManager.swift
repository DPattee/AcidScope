import AcidScopeProtocol
import Foundation
import Synchronization

/// Owns the lock-free audio ring buffer, `AudioRouter`, and active audio capture sources.
/// Guarantees the previous source is torn down cleanly before starting a new source,
/// and protects async source callbacks against stale transitions via a monotonic session token.
public final class AudioEngineManager: @unchecked Sendable {
    public let ringBuffer: LockFreeAudioRingBuffer
    public let router: AudioRouter
    public let inputSource: CoreAudioInputSource
    public let systemAudioProvider: any SystemAudioCaptureProvider
    public let ndiDiscovery: NDIDiscoveryService
    public let ndiAudioSource: NDIAudioReceiveSource

    private struct Callbacks: Sendable {
        var onTargetProcessExited: (@Sendable (String) -> Void)?
        var onSampleRateChanged: (@Sendable (Double) -> Void)?
        var onActiveInputDeviceDisconnected: (@Sendable (String) -> Void)?
        var onNDIConnectionStateChanged: (@Sendable (NDIConnectionState) -> Void)?
    }

    private struct ActiveSession: Sendable {
        var token: UInt64 = 0
        var isActive: Bool = false
        var source: ActiveAudioSource = .stopped
    }

    private let lifecycleLock = Mutex<Void>(())
    private let callbacksBox = Mutex<Callbacks>(Callbacks())
    private let activeSessionBox = Mutex<ActiveSession>(ActiveSession())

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

    public var onNDISourcesChanged: (@Sendable ([NDISourceDescriptor]) -> Void)? {
        get { ndiDiscovery.onSourcesChanged }
        set { ndiDiscovery.onSourcesChanged = newValue }
    }

    public var onNDIConnectionStateChanged: (@Sendable (NDIConnectionState) -> Void)? {
        get { callbacksBox.withLock { $0.onNDIConnectionStateChanged } }
        set { callbacksBox.withLock { $0.onNDIConnectionStateChanged = newValue } }
    }

    public init(
        ringBuffer: LockFreeAudioRingBuffer = LockFreeAudioRingBuffer(capacityFrames: 16_384),
        router: AudioRouter = AudioRouter(),
        systemAudioProvider: (any SystemAudioCaptureProvider)? = nil,
        ndiDiscovery: NDIDiscoveryService? = nil
    ) {
        self.ringBuffer = ringBuffer
        self.router = router
        self.inputSource = CoreAudioInputSource(ringBuffer: ringBuffer)
        let provider = systemAudioProvider ?? ProcessTapSource(ringBuffer: ringBuffer)
        self.systemAudioProvider = provider
        self.ndiDiscovery = ndiDiscovery ?? NDIDiscoveryService()
        self.ndiAudioSource = NDIAudioReceiveSource(ringBuffer: ringBuffer)

        provider.onTargetProcessExited = { [weak self] appName in
            guard let self else { return }
            let didStop = self.activeSessionBox.withLock { session -> Bool in
                guard session.isActive, session.source.type == .appTap else { return false }
                session.token &+= 1
                session.isActive = false
                session.source = .stopped
                return true
            }
            if didStop {
                let callback = self.callbacksBox.withLock { $0.onTargetProcessExited }
                callback?(appName)
            }
        }

        provider.onSampleRateChanged = { [weak self] newRate in
            guard let self else { return }
            let updated = self.activeSessionBox.withLock { session -> Bool in
                guard session.isActive, session.source.type == .systemTap || session.source.type == .appTap else { return false }
                session.source.sampleRate = newRate
                return true
            }
            if updated {
                let callback = self.callbacksBox.withLock { $0.onSampleRateChanged }
                callback?(newRate)
            }
        }

        self.inputSource.onSampleRateChanged = { [weak self] newRate in
            guard let self else { return }
            let updated = self.activeSessionBox.withLock { session -> Bool in
                guard session.isActive, session.source.type == .inputDevice else { return false }
                session.source.sampleRate = newRate
                return true
            }
            if updated {
                let callback = self.callbacksBox.withLock { $0.onSampleRateChanged }
                callback?(newRate)
            }
        }

        self.inputSource.onActiveDeviceDisconnected = { [weak self] deviceName in
            guard let self else { return }
            let didStop = self.activeSessionBox.withLock { session -> Bool in
                guard session.isActive, session.source.type == .inputDevice else { return false }
                session.token &+= 1
                session.isActive = false
                session.source = .stopped
                return true
            }
            if didStop {
                let callback = self.callbacksBox.withLock { $0.onActiveInputDeviceDisconnected }
                callback?(deviceName)
            }
        }

        self.ndiAudioSource.onConnectionStateChanged = { [weak self] state in
            guard let self else { return }
            let updated = self.activeSessionBox.withLock { session -> Bool in
                guard session.isActive, session.source.type == .ndi else { return false }
                session.source.ndiConnectionState = state
                return true
            }
            if updated {
                let callback = self.callbacksBox.withLock { $0.onNDIConnectionStateChanged }
                callback?(state)
            }
        }

        self.ndiAudioSource.onFormatChanged = { [weak self] newRate, newChannels in
            guard let self else { return }
            let updated = self.activeSessionBox.withLock { session -> Bool in
                guard session.isActive, session.source.type == .ndi else { return false }
                session.source.sampleRate = newRate
                session.source.channels = newChannels
                return true
            }
            if updated {
                let callback = self.callbacksBox.withLock { $0.onSampleRateChanged }
                callback?(newRate)
            }
        }
    }

    deinit {
        stopAll()
        stopNDIDiscovery()
    }

    public var activeSource: ActiveAudioSource {
        activeSessionBox.withLock { $0.source }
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

    public func availableNDISources() -> [NDISourceDescriptor] {
        ndiDiscovery.discoveredSources
    }

    public func startNDIDiscovery() {
        ndiDiscovery.start()
    }

    public func stopNDIDiscovery() {
        ndiDiscovery.stop()
    }

    public func refreshNDISources() {
        ndiDiscovery.refreshNow()
    }

    public func updateNDIDiscovery(groups: String?, extraIPs: String?) {
        ndiDiscovery.updateConfiguration(groups: groups, extraIPs: extraIPs)
    }

    /// Updates the stereo channel pair offset live without tearing down the active input device or NDI stream.
    @discardableResult
    public func updateChannelOffset(_ channelOffset: Int) -> ActiveAudioSource {
        let clamped = max(0, channelOffset)
        return lifecycleLock.withLock { _ in
            activeSessionBox.withLock { session -> ActiveAudioSource in
                switch session.source.type {
                case .inputDevice where inputSource.isRunning:
                    inputSource.setChannelOffset(clamped)
                    session.source.channelOffset = clamped
                case .ndi where ndiAudioSource.isRunning:
                    ndiAudioSource.setChannelOffset(clamped)
                    session.source.channelOffset = clamped
                default:
                    break
                }
                return session.source
            }
        }
    }

    public func selectNDISource(name: String, urlAddress: String? = nil, channelOffset: Int = 0) throws -> ActiveAudioSource {
        let clampedOffset = max(0, channelOffset)
        return try lifecycleLock.withLock { _ in
            // Fast path: live channel-offset switch on the already-running NDI source.
            if ndiAudioSource.isRunning,
               activeSessionBox.withLock({ $0.source.type == .ndi && $0.source.identifier == name }) {
                ndiAudioSource.setChannelOffset(clampedOffset)
                return activeSessionBox.withLock { session in
                    session.source.channelOffset = clampedOffset
                    return session.source
                }
            }

            stopAllLocked()
            ringBuffer.requestReset()
            router.resetDSPState()

            let resolvedURL = urlAddress ?? availableNDISources().first(where: { $0.name == name })?.urlAddress
            // Publish provisional `.ndi` session BEFORE starting so immediate `.connecting`/`.connected`/format callbacks are never dropped or overwritten.
            let provisionalToken = activeSessionBox.withLock { session -> UInt64 in
                session.token &+= 1
                session.isActive = true
                session.source = ActiveAudioSource(
                    type: .ndi,
                    identifier: name,
                    displayName: name,
                    channelOffset: clampedOffset,
                    sampleRate: nil,
                    channels: nil,
                    ndiConnectionState: .connecting
                )
                return session.token
            }

            do {
                try ndiAudioSource.start(sourceName: name, urlAddress: resolvedURL, channelOffset: clampedOffset)
            } catch {
                activeSessionBox.withLock { session in
                    if session.token == provisionalToken {
                        session.token &+= 1
                        session.isActive = false
                        session.source = .stopped
                    }
                }
                throw error
            }

            return activeSessionBox.withLock { $0.source }
        }
    }

    public func selectSystemTap() throws -> ActiveAudioSource {
        try lifecycleLock.withLock { _ in
            stopAllLocked()
            ringBuffer.requestReset()
            router.resetDSPState()

            let provisionalToken = activeSessionBox.withLock { session -> UInt64 in
                session.token &+= 1
                session.isActive = true
                session.source = ActiveAudioSource(
                    type: .systemTap,
                    identifier: nil,
                    displayName: "System Audio",
                    channelOffset: 0,
                    sampleRate: 48_000.0,
                    channels: 2
                )
                return session.token
            }

            do {
                try systemAudioProvider.startSystemTapSync()
            } catch {
                activeSessionBox.withLock { session in
                    if session.token == provisionalToken {
                        session.token &+= 1
                        session.isActive = false
                        session.source = .stopped
                    }
                }
                throw error
            }

            let actualRate = systemAudioProvider.activeSampleRate
            return activeSessionBox.withLock { session in
                if session.token == provisionalToken {
                    session.source.sampleRate = actualRate
                }
                return session.source
            }
        }
    }

    public func selectAppTap(bundleIdOrPid: String, displayName: String? = nil) throws -> ActiveAudioSource {
        try lifecycleLock.withLock { _ in
            stopAllLocked()
            ringBuffer.requestReset()
            router.resetDSPState()

            let resolvedName = displayName
                ?? availableRunningApps().first(where: { $0.bundleId == bundleIdOrPid || String($0.pid) == bundleIdOrPid })?.name
                ?? bundleIdOrPid

            let provisionalToken = activeSessionBox.withLock { session -> UInt64 in
                session.token &+= 1
                session.isActive = true
                session.source = ActiveAudioSource(
                    type: .appTap,
                    identifier: bundleIdOrPid,
                    displayName: resolvedName,
                    channelOffset: 0,
                    sampleRate: 48_000.0,
                    channels: 2
                )
                return session.token
            }

            do {
                try systemAudioProvider.startAppTapSync(bundleIdOrPid: bundleIdOrPid)
            } catch {
                activeSessionBox.withLock { session in
                    if session.token == provisionalToken {
                        session.token &+= 1
                        session.isActive = false
                        session.source = .stopped
                    }
                }
                throw error
            }

            let actualRate = systemAudioProvider.activeSampleRate
            return activeSessionBox.withLock { session in
                if session.token == provisionalToken {
                    session.source.sampleRate = actualRate
                }
                return session.source
            }
        }
    }

    public func selectInputDevice(uid: String?, channelOffset: Int = 0) throws -> ActiveAudioSource {
        let clampedOffset = max(0, channelOffset)
        return try lifecycleLock.withLock { _ in
            // Fast path: live channel-offset switch on the already-running input device.
            if inputSource.isRunning,
               let currentUID = inputSource.activeDeviceUID,
               let uid, !uid.isEmpty,
               currentUID == uid,
               activeSessionBox.withLock({ $0.isActive && $0.source.type == .inputDevice }) {
                inputSource.setChannelOffset(clampedOffset)
                return activeSessionBox.withLock { session in
                    session.source.channelOffset = clampedOffset
                    return session.source
                }
            }

            stopAllLocked()
            ringBuffer.requestReset()
            router.resetDSPState()

            let provisionalToken = activeSessionBox.withLock { session -> UInt64 in
                session.token &+= 1
                session.isActive = true
                session.source = ActiveAudioSource(
                    type: .inputDevice,
                    identifier: uid,
                    displayName: "Audio Input",
                    channelOffset: clampedOffset,
                    sampleRate: 48_000.0,
                    channels: 2
                )
                return session.token
            }

            do {
                try inputSource.start(deviceUID: uid, channelOffset: clampedOffset)
            } catch {
                activeSessionBox.withLock { session in
                    if session.token == provisionalToken {
                        session.token &+= 1
                        session.isActive = false
                        session.source = .stopped
                    }
                }
                throw error
            }

            let resolvedUID = inputSource.activeDeviceUID ?? uid
            let resolvedName = inputSource.activeDeviceName.isEmpty ? "Default Input" : inputSource.activeDeviceName
            let resolvedRate = inputSource.activeSampleRate
            let resolvedChannels = inputSource.activeChannelCount

            return activeSessionBox.withLock { session in
                if session.token == provisionalToken {
                    session.source = ActiveAudioSource(
                        type: .inputDevice,
                        identifier: resolvedUID,
                        displayName: resolvedName,
                        channelOffset: clampedOffset,
                        sampleRate: resolvedRate,
                        channels: resolvedChannels
                    )
                }
                return session.source
            }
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
        activeSessionBox.withLock { session in
            session.token &+= 1
            session.isActive = false
            session.source = .stopped
        }
        inputSource.stop()
        systemAudioProvider.stopSync()
        ndiAudioSource.stop()
        ringBuffer.requestReset()
        router.resetDSPState()
    }
}
