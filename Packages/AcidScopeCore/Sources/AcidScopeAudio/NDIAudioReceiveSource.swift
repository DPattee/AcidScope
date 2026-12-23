import AcidScopeProtocol
import CNDIBridge
import Foundation
import Synchronization

public enum NDIAudioReceiveError: Error, Sendable {
    case runtimeUnavailable
    case invalidSourceName
}

/// Receives audio-only NDI streams (`NDIlib_recv_bandwidth_audio_only`) on a dedicated thread
/// and writes normalized stereo Float32 PCM into `LockFreeAudioRingBuffer` with zero allocations per frame.
public final class NDIAudioReceiveSource: @unchecked Sendable {
    private struct State: @unchecked Sendable {
        var thread: Thread?
        var isRunning: Bool = false
        var connectionState: NDIConnectionState = .disconnected
        var sampleRate: Double?
        var channels: Int?
        var sourceName: String = ""
        var sourceURL: String?
        var channelOffset: Int = 0
        var onConnectionStateChanged: (@Sendable (NDIConnectionState) -> Void)?
        var onFormatChanged: (@Sendable (Double, Int) -> Void)?
    }

    private let ringBuffer: LockFreeAudioRingBuffer
    private let lifecycleLock = Mutex<Void>(())
    private let stateBox = Mutex<State>(State())
    private let stopRequestedAtomic = Atomic<Bool>(false)
    private let exitSemaphore = DispatchSemaphore(value: 0)

    public var isRunning: Bool {
        stateBox.withLock { $0.isRunning }
    }

    public var connectionState: NDIConnectionState {
        stateBox.withLock { $0.connectionState }
    }

    public var activeSampleRate: Double? {
        stateBox.withLock { $0.sampleRate }
    }

    public var activeChannels: Int? {
        stateBox.withLock { $0.channels }
    }

    public var onConnectionStateChanged: (@Sendable (NDIConnectionState) -> Void)? {
        get { stateBox.withLock { $0.onConnectionStateChanged } }
        set { stateBox.withLock { $0.onConnectionStateChanged = newValue } }
    }

    public var onFormatChanged: (@Sendable (Double, Int) -> Void)? {
        get { stateBox.withLock { $0.onFormatChanged } }
        set { stateBox.withLock { $0.onFormatChanged = newValue } }
    }

    public init(ringBuffer: LockFreeAudioRingBuffer) {
        self.ringBuffer = ringBuffer
    }

    deinit {
        stop()
    }

    public func start(sourceName: String, urlAddress: String? = nil, channelOffset: Int = 0) throws {
        let trimmed = sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NDIAudioReceiveError.invalidSourceName
        }

        try lifecycleLock.withLock { _ in
            stopLocked()

            guard acidscope_ndi_initialize() else {
                throw NDIAudioReceiveError.runtimeUnavailable
            }

            stopRequestedAtomic.store(false, ordering: .releasing)
            stateBox.withLock { state in
                state.isRunning = true
                state.sourceName = trimmed
                state.sourceURL = urlAddress?.isEmpty == true ? nil : urlAddress
                state.channelOffset = max(0, channelOffset)
                state.sampleRate = nil
                state.channels = nil
            }
            updateConnectionState(.connecting)

            let thread = Thread { [weak self] in
                self?.receiveLoop(sourceName: trimmed, urlAddress: urlAddress?.isEmpty == true ? nil : urlAddress, channelOffset: max(0, channelOffset))
            }
            thread.name = "com.acidscope.audio.ndi.recv"
            thread.qualityOfService = .userInteractive
            stateBox.withLock { $0.thread = thread }
            thread.start()
        }
    }

    public func stop() {
        lifecycleLock.withLock { _ in
            stopLocked()
        }
    }

    private func stopLocked() {
        let shouldWait = stateBox.withLock { state -> Bool in
            guard state.isRunning else { return false }
            return true
        }
        if shouldWait {
            stopRequestedAtomic.store(true, ordering: .releasing)
            exitSemaphore.wait()
            stopRequestedAtomic.store(false, ordering: .releasing)
            stateBox.withLock { state in
                state.thread = nil
                state.isRunning = false
                state.sampleRate = nil
                state.channels = nil
            }
            acidscope_ndi_destroy()
        }
        updateConnectionState(.disconnected)
    }

    private func updateConnectionState(_ next: NDIConnectionState) {
        let cb = stateBox.withLock { state -> (@Sendable (NDIConnectionState) -> Void)? in
            guard state.connectionState != next else { return nil }
            state.connectionState = next
            return state.onConnectionStateChanged
        }
        cb?(next)
    }

    private func updateFormat(sampleRate: Double, channels: Int) {
        let cb = stateBox.withLock { state -> (@Sendable (Double, Int) -> Void)? in
            guard state.sampleRate != sampleRate || state.channels != channels else { return nil }
            state.sampleRate = sampleRate
            state.channels = channels
            return state.onFormatChanged
        }
        cb?(sampleRate, channels)
    }

    private func sleepInterruptible(milliseconds: Int) -> Bool {
        var remaining = milliseconds
        while remaining > 0 {
            if stopRequestedAtomic.load(ordering: .acquiring) {
                return false
            }
            let slice = min(remaining, 100)
            Thread.sleep(forTimeInterval: Double(slice) / 1000.0)
            remaining -= slice
        }
        return !stopRequestedAtomic.load(ordering: .acquiring)
    }

    private func makeReceiver(sourceName: String, urlAddress: String?) -> acidscope_ndi_receiver_t? {
        sourceName.withCString { namePtr in
            let receiverName = "AcidScope Audio"
            return receiverName.withCString { recvNamePtr in
                if let urlAddress, !urlAddress.isEmpty {
                    return urlAddress.withCString { urlPtr in
                        acidscope_ndi_receiver_create_audio_only(namePtr, urlPtr, recvNamePtr)
                    }
                } else {
                    return acidscope_ndi_receiver_create_audio_only(namePtr, nil, recvNamePtr)
                }
            }
        }
    }

    private func reconnectReceiver(_ receiver: acidscope_ndi_receiver_t, sourceName: String, urlAddress: String?) {
        sourceName.withCString { namePtr in
            if let urlAddress, !urlAddress.isEmpty {
                urlAddress.withCString { urlPtr in
                    acidscope_ndi_receiver_connect(receiver, namePtr, urlPtr)
                }
            } else {
                acidscope_ndi_receiver_connect(receiver, namePtr, nil)
            }
        }
    }

    private func receiveLoop(sourceName: String, urlAddress: String?, channelOffset: Int) {
        defer { exitSemaphore.signal() }

        let backoffScheduleMs = [500, 1_000, 2_000, 3_000]
        var backoffIndex = 0
        var receiver: acidscope_ndi_receiver_t?
        var frame = acidscope_ndi_audio_frame_t()
        var lastAudioNanos = DispatchTime.now().uptimeNanoseconds
        let staleTimeoutNanos: UInt64 = 3_000_000_000
        var reportedState: NDIConnectionState = .connecting
        var reportedSampleRate: Double?
        var reportedChannels: Int?

        defer {
            if let receiver {
                acidscope_ndi_receiver_destroy(receiver)
            }
        }

        while !stopRequestedAtomic.load(ordering: .acquiring) {
            if receiver == nil {
                guard let created = makeReceiver(sourceName: sourceName, urlAddress: urlAddress) else {
                    if reportedState != .reconnecting {
                        reportedState = .reconnecting
                        updateConnectionState(.reconnecting)
                    }
                    let delay = backoffScheduleMs[min(backoffIndex, backoffScheduleMs.count - 1)]
                    backoffIndex = min(backoffIndex + 1, backoffScheduleMs.count - 1)
                    if !sleepInterruptible(milliseconds: delay) {
                        break
                    }
                    continue
                }
                receiver = created
                lastAudioNanos = DispatchTime.now().uptimeNanoseconds
            }

            guard let activeReceiver = receiver else { continue }
            let result = acidscope_ndi_receiver_capture_audio(activeReceiver, 100, &frame)

            switch result {
            case ACIDSCOPE_NDI_CAPTURE_AUDIO:
                let channels = Int(frame.channels)
                let sampleCount = Int(frame.sample_count)
                let strideBytes = Int(frame.channel_stride_bytes)
                let sampleRate = Double(frame.sample_rate)

                if let planarBase = frame.planar_data, channels > 0, sampleCount > 0, strideBytes >= sampleCount * MemoryLayout<Float>.size {
                    let rawBytes = UnsafeRawPointer(planarBase)
                    let chL = min(max(0, channelOffset), channels - 1)
                    let chR = (chL + 1 < channels) ? (chL + 1) : chL
                    let leftPtr = rawBytes.advanced(by: chL * strideBytes).assumingMemoryBound(to: Float.self)
                    if channels == 1 || chL == chR {
                        ringBuffer.writeMono(leftPtr, frameCount: sampleCount)
                    } else {
                        let rightPtr = rawBytes.advanced(by: chR * strideBytes).assumingMemoryBound(to: Float.self)
                        ringBuffer.writePlanarStereo(left: leftPtr, right: rightPtr, frameCount: sampleCount)
                    }
                    lastAudioNanos = DispatchTime.now().uptimeNanoseconds
                    backoffIndex = 0
                    if reportedSampleRate != sampleRate || reportedChannels != channels {
                        reportedSampleRate = sampleRate
                        reportedChannels = channels
                        updateFormat(sampleRate: sampleRate, channels: channels)
                    }
                    if reportedState != .connected {
                        reportedState = .connected
                        updateConnectionState(.connected)
                    }
                }
                acidscope_ndi_receiver_free_audio(activeReceiver)

            case ACIDSCOPE_NDI_CAPTURE_ERROR:
                if reportedState != .reconnecting {
                    reportedState = .reconnecting
                    updateConnectionState(.reconnecting)
                }
                acidscope_ndi_receiver_destroy(activeReceiver)
                receiver = nil
                let delay = backoffScheduleMs[min(backoffIndex, backoffScheduleMs.count - 1)]
                backoffIndex = min(backoffIndex + 1, backoffScheduleMs.count - 1)
                if !sleepInterruptible(milliseconds: delay) {
                    return
                }

            case ACIDSCOPE_NDI_CAPTURE_NONE:
                let now = DispatchTime.now().uptimeNanoseconds
                if (now &- lastAudioNanos) > staleTimeoutNanos && acidscope_ndi_receiver_get_connections(activeReceiver) == 0 {
                    if reportedState != .reconnecting {
                        reportedState = .reconnecting
                        updateConnectionState(.reconnecting)
                    }
                    reconnectReceiver(activeReceiver, sourceName: sourceName, urlAddress: urlAddress)
                    let delay = backoffScheduleMs[min(backoffIndex, backoffScheduleMs.count - 1)]
                    backoffIndex = min(backoffIndex + 1, backoffScheduleMs.count - 1)
                    lastAudioNanos = DispatchTime.now().uptimeNanoseconds
                    if !sleepInterruptible(milliseconds: delay) {
                        return
                    }
                }

            case ACIDSCOPE_NDI_CAPTURE_STATUS_CHANGE,
                 ACIDSCOPE_NDI_CAPTURE_OTHER:
                break

            default:
                break
            }
        }
    }
}
