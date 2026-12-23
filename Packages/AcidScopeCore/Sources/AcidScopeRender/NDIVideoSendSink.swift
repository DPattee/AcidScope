import AcidScopeAudio
import AcidScopeProtocol
import CNDIBridge
import Foundation
import Metal
import Synchronization

/// Zero-copy GPU-accelerated NDI video sender sink (`NDIlib_send_send_video_async_v2` + optional audio v3).
/// Uses double-buffered `storageModeShared` `MTLBuffer`s so NDI transmits Buffer A while Metal encodes Buffer B.
public final class NDIVideoSendSink: @unchecked Sendable {
    private let surfacePool: IOSurfacePool
    private let converter: MetalUYVYConverter
    private let commandQueue: MTLCommandQueue
    private let sendQueue = DispatchQueue(label: "com.acidscope.ndi.send", qos: .userInitiated)
    private let submitQueue = DispatchQueue(label: "com.acidscope.ndi.submit", qos: .userInitiated)
    private let audioRingBuffer = LockFreeAudioRingBuffer(capacityFrames: 8_192)
    private let senderLock = Mutex<Void>(())

    private struct ConfigState: Sendable {
        var config: NDIVideoState = NDIVideoState()
        var hudState: NDIHUDBurnInState?
        var scalingMode: AspectScalingMode = .aspectFill
        var activeSourceName: String?
        var isRunning: Bool = false
        var nextDueNanos: UInt64 = 0
        var sentInitialFrame: Bool = false
    }

    private let configBox = Mutex<ConfigState>(ConfigState())
    private let receiverCountAtomic = Atomic<Int>(0)
    private let isEncoding = Atomic<Bool>(false)
    private let isAcceptingFramesAtomic = Atomic<Bool>(false)
    private let isAcceptingAudioAtomic = Atomic<Bool>(false)
    private let audioDrainScheduled = Atomic<Bool>(false)
    private let audioSampleRateAtomic = Atomic<UInt64>(48_000)
    private let onReceiverCountChangedBox = Mutex<(@Sendable (Int) -> Void)?>(nil)
    private let onConfigurationAppliedBox = Mutex<(@Sendable (String?, Int) -> Void)?>(nil)

    // Exclusively owned by `sendQueue`
    private var sender: acidscope_ndi_sender_t?
    private var senderGeneration: UInt64 = 0
    private var senderStreamName: String = ""
    private var senderGroups: String?
    private var outputBuffers: [MTLBuffer] = []
    private var allocatedWidth: Int = 0
    private var allocatedHeight: Int = 0
    private var allocatedFormat: NDIPixelFormat = .uyvy
    private var nextBufferIndex: Int = 0
    private var connectionPollTimer: DispatchSourceTimer?
    private var currentPollIntervalMs: Int = 0
    private var audioInterleavedScratch = [Float](repeating: 0, count: 2_048 * 2)
    private var audioPlanarScratch = [Float](repeating: 0, count: 2_048 * 2)
    private var ndiInitialized: Bool = false

    public var onReceiverCountChanged: (@Sendable (Int) -> Void)? {
        get { onReceiverCountChangedBox.withLock { $0 } }
        set { onReceiverCountChangedBox.withLock { $0 = newValue } }
    }

    public var onConfigurationApplied: (@Sendable (String?, Int) -> Void)? {
        get { onConfigurationAppliedBox.withLock { $0 } }
        set { onConfigurationAppliedBox.withLock { $0 = newValue } }
    }

    public var activeSourceName: String? {
        configBox.withLock { $0.activeSourceName }
    }

    public var receiverCount: Int {
        receiverCountAtomic.load(ordering: .acquiring)
    }

    public var isRunning: Bool {
        configBox.withLock { $0.isRunning }
    }

    public var isAcceptingFrames: Bool {
        isAcceptingFramesAtomic.load(ordering: .acquiring)
    }

    var hasSentInitialFrame: Bool {
        configBox.withLock { $0.sentInitialFrame }
    }

    var currentHUDState: NDIHUDBurnInState? {
        configBox.withLock { $0.hudState }
    }

    public static func estimatedBandwidthMbps(for config: NDIVideoState) -> Double {
        let pixelsPerSec = Double(max(2, config.width & ~1)) * Double(max(2, config.height)) * max(1.0, config.fps)
        // Conservative empirical estimates matching NDI SpeedHQ compression:
        // 1080p60 UYVY ~125 Mbps, BGRA ~250 Mbps.
        let baseScale = pixelsPerSec / (1920.0 * 1080.0 * 60.0)
        let refMbps: Double = (config.pixelFormat == .bgra) ? 250.0 : 125.0
        return baseScale * refMbps
    }

    public static func fpsFraction(for fps: Double) -> (num: Int32, den: Int32) {
        if abs(fps - 59.94) < 0.02 {
            return (60_000, 1_001)
        }
        if abs(fps - 29.97) < 0.02 {
            return (30_000, 1_001)
        }
        if abs(fps - 23.976) < 0.02 {
            return (24_000, 1_001)
        }
        let rounded = fps.rounded()
        if abs(fps - rounded) < 0.005 {
            return (Int32(max(1, rounded)) * 1_000, 1_000)
        }
        return (Int32(max(1, (fps * 1_000.0).rounded())), 1_000)
    }

    public init?(surfacePool: IOSurfacePool) {
        self.surfacePool = surfacePool
        guard let queue = surfacePool.device.makeCommandQueue(),
              let converter = try? MetalUYVYConverter(device: surfacePool.device) else {
            return nil
        }
        self.commandQueue = queue
        self.converter = converter
    }

    deinit {
        stop()
    }

    public func updateHUDState(_ state: NDIHUDBurnInState?) {
        configBox.withLock { $0.hudState = state }
    }

    public func updateScalingMode(_ mode: AspectScalingMode) {
        configBox.withLock { $0.scalingMode = mode }
    }

    public func updateConfiguration(_ newConfig: NDIVideoState) {
        let sanitized = NDIVideoState(
            enabled: newConfig.enabled,
            streamName: newConfig.streamName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "AcidScope"
                : newConfig.streamName.trimmingCharacters(in: .whitespacesAndNewlines),
            groups: newConfig.groups?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
                ? nil
                : newConfig.groups?.trimmingCharacters(in: .whitespacesAndNewlines),
            width: max(16, newConfig.width & ~1),
            height: max(16, newConfig.height & ~1),
            fps: max(1.0, min(newConfig.fps, 120.0)),
            pixelFormat: newConfig.pixelFormat,
            includeAudio: newConfig.includeAudio,
            hudBurnIn: newConfig.hudBurnIn,
            pauseWhenNoReceivers: newConfig.pauseWhenNoReceivers,
            receiverCount: receiverCount
        )

        configBox.withLock { state in
            let fpsChanged = abs(state.config.fps - sanitized.fps) > 0.001
            state.config = sanitized
            if !sanitized.enabled {
                state.sentInitialFrame = false
                state.nextDueNanos = 0
            } else if fpsChanged {
                state.nextDueNanos = 0
            }
        }

        if sanitized.enabled {
            audioRingBuffer.requestReset()
        }

        sendQueue.async { [weak self] in
            self?.applyConfigurationOnQueue(sanitized)
        }
    }

    /// Blocks until previously enqueued configuration and frame-submission work completes.
    public func waitUntilIdle() {
        sendQueue.sync {}
        submitQueue.sync {}
    }

    public func stop() {
        isAcceptingFramesAtomic.store(false, ordering: .releasing)
        isAcceptingAudioAtomic.store(false, ordering: .releasing)
        configBox.withLock { state in
            state.config = NDIVideoState(
                enabled: false,
                streamName: state.config.streamName,
                groups: state.config.groups,
                width: state.config.width,
                height: state.config.height,
                fps: state.config.fps,
                pixelFormat: state.config.pixelFormat,
                includeAudio: state.config.includeAudio,
                hudBurnIn: state.config.hudBurnIn,
                pauseWhenNoReceivers: state.config.pauseWhenNoReceivers,
                receiverCount: 0
            )
            state.isRunning = false
            state.activeSourceName = nil
            state.sentInitialFrame = false
            state.nextDueNanos = 0
        }
        sendQueue.sync {
            teardownSenderOnQueue()
        }
        updateReceiverCount(0)
    }

    /// Submits the latest published `IOSurfacePool` frame for GPU conversion and async NDI send.
    /// Safe to invoke from the OpenGL render thread — never blocks on GPU completion or network I/O.
    public func submitLatestFrame() {
        guard isAcceptingFramesAtomic.load(ordering: .acquiring) else { return }

        let now = DispatchTime.now().uptimeNanoseconds
        let candidate = configBox.withLock { state -> (NDIVideoState, NDIHUDBurnInState?, AspectScalingMode, UInt64)? in
            guard state.isRunning, state.config.enabled else { return nil }
            let receivers = receiverCountAtomic.load(ordering: .acquiring)
            let isInitial = !state.sentInitialFrame
            if !isInitial && state.config.pauseWhenNoReceivers && receivers == 0 {
                return nil
            }
            let intervalNanos = UInt64((1_000_000_000.0 / max(1.0, state.config.fps)).rounded())
            let jitterToleranceNanos = intervalNanos / 10
            if !isInitial && state.nextDueNanos != 0 && (now &+ jitterToleranceNanos) < state.nextDueNanos {
                return nil
            }
            let hud = state.config.hudBurnIn ? state.hudState : nil
            return (state.config, hud, state.scalingMode, intervalNanos)
        }
        guard let (config, hudState, scalingMode, intervalNanos) = candidate else { return }

        // Only 1 GPU conversion in flight at a time so we never overwrite a buffer owned by NDI async.
        guard isEncoding.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing).exchanged else {
            return
        }

        guard let lease = surfacePool.acquireLatestTexture() else {
            isEncoding.store(false, ordering: .releasing)
            return
        }

        configBox.withLock { state in
            if state.nextDueNanos == 0 || now > state.nextDueNanos &+ (intervalNanos &* 2) {
                state.nextDueNanos = now &+ intervalNanos
            } else {
                state.nextDueNanos = state.nextDueNanos &+ intervalNanos
            }
        }

        sendQueue.async { [weak self] in
            guard let self else {
                lease.release()
                return
            }
            self.encodeAndSendOnQueue(lease: lease, config: config, hudState: hudState, scalingMode: scalingMode)
        }
    }

    /// Lock-free ingestion of clean pre-AGC / pre-`AudioRouter` interleaved stereo PCM (or silence when muted) from the GL render thread.
    public func submitProcessedAudio(
        interleavedStereo: UnsafePointer<Float>,
        frameCount: Int,
        sampleRate: Double
    ) {
        guard frameCount > 0, isAcceptingAudioAtomic.load(ordering: .acquiring) else { return }
        let sr = UInt64(max(8_000.0, sampleRate).rounded())
        audioSampleRateAtomic.store(sr, ordering: .relaxed)
        audioRingBuffer.writeInterleavedStereo(interleavedStereo, frameCount: frameCount)

        if audioDrainScheduled.compareExchange(expected: false, desired: true, ordering: .acquiringAndReleasing).exchanged {
            sendQueue.async { [weak self] in
                self?.drainAudioOnQueue()
            }
        }
    }

    // MARK: - Serial Queue Implementation

    private func applyConfigurationOnQueue(_ config: NDIVideoState) {
        guard config.enabled else {
            isAcceptingFramesAtomic.store(false, ordering: .releasing)
            isAcceptingAudioAtomic.store(false, ordering: .releasing)
            teardownSenderOnQueue()
            configBox.withLock {
                $0.isRunning = false
                $0.activeSourceName = nil
            }
            updateReceiverCount(0)
            let cb = onConfigurationAppliedBox.withLock { $0 }
            cb?(nil, 0)
            return
        }

        if !ndiInitialized {
            guard acidscope_ndi_initialize() else {
                isAcceptingFramesAtomic.store(false, ordering: .releasing)
                isAcceptingAudioAtomic.store(false, ordering: .releasing)
                return
            }
            ndiInitialized = true
        }

        let needsSenderRecreate = (sender == nil) || (senderStreamName != config.streamName) || (senderGroups != config.groups)
        if needsSenderRecreate {
            // Stop accepting new frames and wait for any in-flight GPU buffer before flushing/destroying sender.
            isAcceptingFramesAtomic.store(false, ordering: .releasing)
            isAcceptingAudioAtomic.store(false, ordering: .releasing)
            waitForInFlightEncoding()
            destroySenderOnlyOnQueue()

            let created: acidscope_ndi_sender_t? = config.streamName.withCString { namePtr in
                if let groups = config.groups, !groups.isEmpty {
                    return groups.withCString { groupsPtr in
                        acidscope_ndi_sender_create(namePtr, groupsPtr, false, false)
                    }
                } else {
                    return acidscope_ndi_sender_create(namePtr, nil, false, false)
                }
            }
            guard let created else {
                isAcceptingFramesAtomic.store(false, ordering: .releasing)
                isAcceptingAudioAtomic.store(false, ordering: .releasing)
                configBox.withLock {
                    $0.isRunning = false
                    $0.activeSourceName = nil
                }
                return
            }
            sender = created
            senderGeneration &+= 1
            senderStreamName = config.streamName
            senderGroups = config.groups
            senderLock.withLock { _ in
                nextBufferIndex = 0
            }

            let fullName: String?
            if let cName = acidscope_ndi_sender_get_source_name(created) {
                let s = String(cString: cName)
                fullName = s.isEmpty ? config.streamName : s
            } else {
                fullName = config.streamName
            }
            configBox.withLock {
                $0.activeSourceName = fullName
                $0.isRunning = true
                $0.sentInitialFrame = false
                $0.nextDueNanos = 0
            }
        }

        ensureBuffersOnQueue(width: config.width, height: config.height, format: config.pixelFormat)
        isAcceptingFramesAtomic.store(!outputBuffers.isEmpty && sender != nil, ordering: .releasing)
        refreshAudioAcceptanceFlag(config: config)
        configurePollTimerOnQueue(config: config)

        // Emit one initial frame immediately if a frame is already published so receivers negotiate quickly.
        if needsSenderRecreate {
            pollReceiversOnQueue()
            submitLatestFrame()
        }
        let appliedName = configBox.withLock { $0.activeSourceName }
        let appliedRX = receiverCountAtomic.load(ordering: .acquiring)
        let cb = onConfigurationAppliedBox.withLock { $0 }
        cb?(appliedName, appliedRX)
    }

    private func ensureBuffersOnQueue(width: Int, height: Int, format: NDIPixelFormat) {
        let alignedW = max(16, width & ~1)
        let alignedH = max(16, height & ~1)
        if outputBuffers.count == 2,
           allocatedWidth == alignedW,
           allocatedHeight == alignedH,
           allocatedFormat == format {
            return
        }

        // Flush NDI's async pointer reference before releasing old buffers.
        isAcceptingFramesAtomic.store(false, ordering: .releasing)
        waitForInFlightEncoding()
        senderLock.withLock { _ in
            if let sender {
                acidscope_ndi_sender_send_video_async(sender, nil, 0, 0, 0, ACIDSCOPE_NDI_PIXEL_UYVY, 60, 1)
            }
        }
        outputBuffers.removeAll()

        let bytesPerPixel = (format == .bgra) ? 4 : 2
        let totalBytes = alignedW * alignedH * bytesPerPixel
        guard let bufA = surfacePool.device.makeBuffer(length: totalBytes, options: .storageModeShared),
              let bufB = surfacePool.device.makeBuffer(length: totalBytes, options: .storageModeShared) else {
            allocatedWidth = 0
            allocatedHeight = 0
            return
        }
        bufA.label = "AcidScope.NDI.VideoBufferA"
        bufB.label = "AcidScope.NDI.VideoBufferB"
        outputBuffers = [bufA, bufB]
        allocatedWidth = alignedW
        allocatedHeight = alignedH
        allocatedFormat = format
        senderLock.withLock { _ in
            nextBufferIndex = 0
        }
    }

    private func waitForInFlightEncoding() {
        let deadline = Date(timeIntervalSinceNow: 0.5)
        while isEncoding.load(ordering: .acquiring) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.002)
        }
        submitQueue.sync {}
    }

    private func encodeAndSendOnQueue(
        lease: IOSurfacePool.TextureLease,
        config: NDIVideoState,
        hudState: NDIHUDBurnInState?,
        scalingMode: AspectScalingMode
    ) {
        guard let _ = sender, outputBuffers.count == 2 else {
            lease.release()
            isEncoding.store(false, ordering: .releasing)
            return
        }

        let targetW = allocatedWidth
        let targetH = allocatedHeight
        let targetFmt = allocatedFormat
        let bufferIndex = senderLock.withLock { _ in nextBufferIndex }
        let buffer = outputBuffers[bufferIndex]

        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            lease.release()
            isEncoding.store(false, ordering: .releasing)
            return
        }

        let encoded: Bool
        switch targetFmt {
        case .uyvy:
            encoded = converter.encodeUYVY(
                commandBuffer: commandBuffer,
                source: lease.texture,
                destination: buffer,
                outWidth: targetW,
                outHeight: targetH,
                flipY: true,
                scalingMode: scalingMode,
                hudState: hudState
            )
        case .bgra:
            encoded = converter.encodeBGRA(
                commandBuffer: commandBuffer,
                source: lease.texture,
                destination: buffer,
                outWidth: targetW,
                outHeight: targetH,
                flipY: true,
                scalingMode: scalingMode,
                hudState: hudState
            )
        }

        guard encoded else {
            lease.release()
            isEncoding.store(false, ordering: .releasing)
            return
        }

        let capturedGeneration = senderGeneration
        let fraction = Self.fpsFraction(for: config.fps)
        let lineStride = Int32(targetW * (targetFmt == .bgra ? 4 : 2))
        let cFormat: acidscope_ndi_pixel_format_t = (targetFmt == .bgra) ? ACIDSCOPE_NDI_PIXEL_BGRA : ACIDSCOPE_NDI_PIXEL_UYVY
        let bufferAddress = UInt(bitPattern: buffer.contents())

        commandBuffer.addCompletedHandler { [weak self] completed in
            lease.release()
            let didComplete = (completed.status == .completed)
            guard let self else { return }
            self.submitQueue.async {
                defer {
                    self.isEncoding.store(false, ordering: .releasing)
                }
                guard didComplete,
                      self.isAcceptingFramesAtomic.load(ordering: .acquiring),
                      let rawPtr = UnsafePointer<UInt8>(bitPattern: bufferAddress) else {
                    return
                }
                var didSend = false
                self.senderLock.withLock { _ in
                    guard let currentSender = self.sender,
                          self.senderGeneration == capturedGeneration else {
                        return
                    }
                    if acidscope_ndi_sender_send_video_async(
                        currentSender,
                        rawPtr,
                        Int32(targetW),
                        Int32(targetH),
                        lineStride,
                        cFormat,
                        fraction.num,
                        fraction.den
                    ) {
                        // Advance buffer index ONLY after NDI accepts the async frame pointer.
                        self.nextBufferIndex = (bufferIndex + 1) & 1
                        didSend = true
                    }
                }
                if didSend {
                    self.configBox.withLock { $0.sentInitialFrame = true }
                }
            }
        }
        commandBuffer.commit()
    }

    private func drainAudioOnQueue() {
        audioDrainScheduled.store(false, ordering: .releasing)
        guard let activeSender = sender, isAcceptingAudioAtomic.load(ordering: .acquiring) else {
            return
        }

        let sampleRate = Int32(audioSampleRateAtomic.load(ordering: .relaxed))
        let maxFrames = audioInterleavedScratch.count / 2

        while isAcceptingAudioAtomic.load(ordering: .acquiring) {
            let framesRead = audioInterleavedScratch.withUnsafeMutableBufferPointer { buf -> Int in
                guard let base = buf.baseAddress else { return 0 }
                return audioRingBuffer.readInterleavedStereo(into: base, maxFrames: maxFrames)
            }
            guard framesRead > 0 else { break }

            let strideBytes = Int32(framesRead * MemoryLayout<Float>.size)
            audioInterleavedScratch.withUnsafeBufferPointer { srcBuf in
                audioPlanarScratch.withUnsafeMutableBufferPointer { dstBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    let dstRight = dst.advanced(by: framesRead)
                    for i in 0..<framesRead {
                        dst[i] = src[i * 2]
                        dstRight[i] = src[i * 2 + 1]
                    }
                    acidscope_ndi_sender_send_audio_planar_f32(
                        activeSender,
                        dst,
                        sampleRate,
                        2,
                        Int32(framesRead),
                        strideBytes
                    )
                }
            }
        }
    }

    private func configurePollTimerOnQueue(config: NDIVideoState) {
        let receivers = receiverCountAtomic.load(ordering: .acquiring)
        let desiredMs = (config.pauseWhenNoReceivers && receivers == 0) ? 250 : 500
        if connectionPollTimer != nil && currentPollIntervalMs == desiredMs {
            return
        }
        connectionPollTimer?.cancel()
        connectionPollTimer = nil
        currentPollIntervalMs = desiredMs

        let timer = DispatchSource.makeTimerSource(queue: sendQueue)
        timer.schedule(deadline: .now() + .milliseconds(desiredMs), repeating: .milliseconds(desiredMs))
        timer.setEventHandler { [weak self] in
            self?.pollReceiversOnQueue()
        }
        timer.resume()
        connectionPollTimer = timer
    }

    private func pollReceiversOnQueue() {
        guard let activeSender = sender else { return }
        let count = Int(max(0, acidscope_ndi_sender_get_connections(activeSender, 0)))
        let changed = updateReceiverCount(count)
        let config = configBox.withLock { $0.config }
        refreshAudioAcceptanceFlag(config: config)
        if changed {
            configurePollTimerOnQueue(config: config)
        }
    }

    private func refreshAudioAcceptanceFlag(config: NDIVideoState) {
        let receivers = receiverCountAtomic.load(ordering: .acquiring)
        let accepting = sender != nil
            && config.enabled
            && config.includeAudio
            && (!config.pauseWhenNoReceivers || receivers > 0)
        isAcceptingAudioAtomic.store(accepting, ordering: .releasing)
    }

    @discardableResult
    private func updateReceiverCount(_ count: Int) -> Bool {
        let previous = receiverCountAtomic.exchange(count, ordering: .acquiringAndReleasing)
        guard previous != count else { return false }
        configBox.withLock { state in
            state.config = NDIVideoState(
                enabled: state.config.enabled,
                streamName: state.config.streamName,
                groups: state.config.groups,
                width: state.config.width,
                height: state.config.height,
                fps: state.config.fps,
                pixelFormat: state.config.pixelFormat,
                includeAudio: state.config.includeAudio,
                hudBurnIn: state.config.hudBurnIn,
                pauseWhenNoReceivers: state.config.pauseWhenNoReceivers,
                receiverCount: count
            )
        }
        let cb = onReceiverCountChangedBox.withLock { $0 }
        cb?(count)
        return true
    }

    private func destroySenderOnlyOnQueue() {
        connectionPollTimer?.cancel()
        connectionPollTimer = nil
        currentPollIntervalMs = 0
        senderLock.withLock { _ in
            if let activeSender = sender {
                acidscope_ndi_sender_destroy(activeSender)
                sender = nil
            }
        }
        senderStreamName = ""
        senderGroups = nil
    }

    private func teardownSenderOnQueue() {
        waitForInFlightEncoding()
        destroySenderOnlyOnQueue()
        outputBuffers.removeAll()
        allocatedWidth = 0
        allocatedHeight = 0
        if ndiInitialized {
            acidscope_ndi_destroy()
            ndiInitialized = false
        }
    }
}
