import AcidScopeProtocol
import Foundation
import Synchronization

/// Owns the lock-free audio ring buffer, `AudioRouter`, and active audio capture source.
/// Guarantees the previous source is torn down cleanly before starting a new source.
public final class AudioEngineManager: @unchecked Sendable {
    public let ringBuffer: LockFreeAudioRingBuffer
    public let router: AudioRouter
    public let inputSource: CoreAudioInputSource

    private let activeSourceBox = Mutex<ActiveAudioSource>(
        ActiveAudioSource(type: .inputDevice, displayName: "Stopped")
    )

    public var onInputDevicesChanged: (@Sendable ([AudioInputDevice]) -> Void)? {
        get { inputSource.onDevicesChanged }
        set { inputSource.onDevicesChanged = newValue }
    }

    public init(
        ringBuffer: LockFreeAudioRingBuffer = LockFreeAudioRingBuffer(capacityFrames: 16_384),
        router: AudioRouter = AudioRouter()
    ) {
        self.ringBuffer = ringBuffer
        self.router = router
        self.inputSource = CoreAudioInputSource(ringBuffer: ringBuffer)
    }

    public var activeSource: ActiveAudioSource {
        activeSourceBox.withLock { $0 }
    }

    public func availableInputDevices() -> [AudioInputDevice] {
        CoreAudioInputSource.enumerateInputDevices()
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
        activeSourceBox.withLock {
            $0 = ActiveAudioSource(type: .inputDevice, displayName: "Stopped")
        }
    }
}
