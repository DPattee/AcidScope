import AcidScopeAudio
import AcidScopeProtocol
import Foundation
import Synchronization

/// Dedicated OpenGL Render Thread owning `ProjectMOffscreenEngine` exclusively.
/// Drains PCM from `LockFreeAudioRingBuffer`, runs `AudioRouter`, processes queued control commands,
/// renders into quad-buffered `IOSurface`s, and publishes completed slots to `IOSurfacePool`.
public final class RenderCoordinator: @unchecked Sendable {
    private enum Command: Sendable {
        case loadPreset(path: String, smooth: Bool)
        case setPlayback(PlaybackState)
        case resize(width: Int, height: Int)
        case setTargetFPS(Double)
        case setPaused(Bool)
        case setIdle(Bool)
        case stop
    }

    private struct Callbacks: Sendable {
        var onAudioLevels: (@Sendable (AudioLevels) -> Void)?
        var onMetrics: (@Sendable (RenderMetrics) -> Void)?
        var onPresetSwitchFailed: (@Sendable (String, String) -> Void)?
        var onPresetSwitchRequested: (@Sendable (Bool) -> Void)?
        var onError: (@Sendable (String) -> Void)?
        var onFramePublished: (@Sendable () -> Void)?
        var onProcessedPCM: (@Sendable (UnsafePointer<Float>, Int, Double) -> Void)?
        var ndiReceiverCountProvider: (@Sendable () -> Int)?
    }

    private struct RunHandle: @unchecked Sendable {
        let thread: Thread
        let exitSemaphore: DispatchSemaphore
    }

    private struct ThreadState: @unchecked Sendable {
        var runHandle: RunHandle?
        var isRunning: Bool = false
    }

    public let surfacePool: IOSurfacePool
    public let ringBuffer: LockFreeAudioRingBuffer
    public let audioRouter: AudioRouter

    private let commandQueue = Mutex<[Command]>([])
    private let callbacksBox = Mutex<Callbacks>(Callbacks())
    private let lifecycleLock = Mutex<ThreadState>(ThreadState())
    private let sampleRateBox = Mutex<Double>(48_000.0)
    private let wakeCondition = NSCondition()
    private let pacerQueue = DispatchQueue(label: "com.acidscope.render.pacer", qos: .userInteractive)
    private var pacerTimer: DispatchSourceTimer?
    private var pacerArmedFPS: Double = 0
    private var displaySyncActive = false
    private var hasPendingDisplayTick = false
    private var hasPendingTimerTick = false
    private var hasPendingCommands = false

    private let initialWidth: Int
    private let initialHeight: Int
    private let initialFPS: Double

    public var onAudioLevels: (@Sendable (AudioLevels) -> Void)? {
        get { callbacksBox.withLock { $0.onAudioLevels } }
        set { callbacksBox.withLock { $0.onAudioLevels = newValue } }
    }

    public var onMetrics: (@Sendable (RenderMetrics) -> Void)? {
        get { callbacksBox.withLock { $0.onMetrics } }
        set { callbacksBox.withLock { $0.onMetrics = newValue } }
    }

    public var onPresetSwitchFailed: (@Sendable (String, String) -> Void)? {
        get { callbacksBox.withLock { $0.onPresetSwitchFailed } }
        set { callbacksBox.withLock { $0.onPresetSwitchFailed = newValue } }
    }

    public var onPresetSwitchRequested: (@Sendable (Bool) -> Void)? {
        get { callbacksBox.withLock { $0.onPresetSwitchRequested } }
        set { callbacksBox.withLock { $0.onPresetSwitchRequested = newValue } }
    }

    public var onError: (@Sendable (String) -> Void)? {
        get { callbacksBox.withLock { $0.onError } }
        set { callbacksBox.withLock { $0.onError = newValue } }
    }

    public var onFramePublished: (@Sendable () -> Void)? {
        get { callbacksBox.withLock { $0.onFramePublished } }
        set { callbacksBox.withLock { $0.onFramePublished = newValue } }
    }

    public var onProcessedPCM: (@Sendable (UnsafePointer<Float>, Int, Double) -> Void)? {
        get { callbacksBox.withLock { $0.onProcessedPCM } }
        set { callbacksBox.withLock { $0.onProcessedPCM = newValue } }
    }

    public var ndiReceiverCountProvider: (@Sendable () -> Int)? {
        get { callbacksBox.withLock { $0.ndiReceiverCountProvider } }
        set { callbacksBox.withLock { $0.ndiReceiverCountProvider = newValue } }
    }

    public var isRunning: Bool {
        lifecycleLock.withLock { $0.isRunning }
    }

    public init(
        surfacePool: IOSurfacePool,
        ringBuffer: LockFreeAudioRingBuffer,
        audioRouter: AudioRouter,
        width: Int = 1280,
        height: Int = 720,
        targetFPS: Int = 60
    ) {
        self.surfacePool = surfacePool
        self.ringBuffer = ringBuffer
        self.audioRouter = audioRouter
        self.initialWidth = max(16, width)
        self.initialHeight = max(16, height)
        self.initialFPS = Double(max(1, min(targetFPS, 120)))
    }

    deinit {
        stop()
    }

    public func setAudioSampleRate(_ sampleRate: Double) {
        sampleRateBox.withLock { $0 = max(8_000.0, sampleRate) }
    }

    private final class InitErrorBox: Sendable {
        private let value = Mutex<String?>(nil)
        func set(_ error: String?) { value.withLock { $0 = error } }
        func get() -> String? { value.withLock { $0 } }
    }

    /// Starts the dedicated GL render thread and waits for context initialization.
    /// Uses fresh per-run semaphores so init failures or restarts never corrupt semaphore state.
    public func start() throws {
        let initSem = DispatchSemaphore(value: 0)
        let exitSem = DispatchSemaphore(value: 0)
        let initErrorBox = InitErrorBox()

        let thread = Thread { [weak self] in
            // Unconditionally signal exit semaphore on exit so callers/deinit never deadlock.
            defer { exitSem.signal() }
            guard let self else {
                initErrorBox.set("RenderCoordinator deallocated before start")
                initSem.signal()
                return
            }
            self.renderThreadMain(initSemaphore: initSem, initErrorBox: initErrorBox)
        }
        thread.name = "com.acidscope.render.gl"
        thread.qualityOfService = .userInteractive

        let handle = RunHandle(thread: thread, exitSemaphore: exitSem)
        let alreadyRunning = lifecycleLock.withLock { state -> Bool in
            if state.isRunning { return true }
            state.isRunning = true
            state.runHandle = handle
            return false
        }
        if alreadyRunning { return }

        thread.start()

        initSem.wait()
        if let err = initErrorBox.get() {
            // Atomically claim the handle so concurrent `stop()` and failing `start()` never double-wait on `exitSem`.
            let claimedByStart = lifecycleLock.withLock { state -> Bool in
                guard state.runHandle?.thread === thread else { return false }
                state.runHandle = nil
                state.isRunning = false
                return true
            }
            if claimedByStart {
                exitSem.wait()
            }
            throw ProjectMEngineError.initializationFailed(err)
        }
    }

    /// Signals the render thread to stop and synchronously waits for GL cleanup
    /// (guarding against self-deadlock if invoked from the render thread itself).
    public func stop() {
        let handle = lifecycleLock.withLock { state -> RunHandle? in
            guard state.isRunning else { return nil }
            state.isRunning = false
            let current = state.runHandle
            state.runHandle = nil
            return current
        }
        guard let handle else { return }

        enqueue(.stop)
        if Thread.current !== handle.thread {
            handle.exitSemaphore.wait()
        }
        surfacePool.clear()
    }

    public func loadPreset(at path: String, transition: TransitionType = .soft) {
        enqueue(.loadPreset(path: path, smooth: transition == .soft))
    }

    public func applyPlaybackState(_ state: PlaybackState) {
        enqueue(.setPlayback(state))
    }

    public func resize(width: Int, height: Int) {
        enqueue(.resize(width: max(16, width), height: max(16, height)))
    }

    public func setTargetFPS(_ fps: Int) {
        setTargetFPS(Double(fps))
    }

    public func setTargetFPS(_ fps: Double) {
        enqueue(.setTargetFPS(max(1.0, min(fps, 120.0))))
    }

    public func setPaused(_ paused: Bool) {
        enqueue(.setPaused(paused))
    }

    public func setIdle(_ idle: Bool) {
        enqueue(.setIdle(idle))
    }

    public func setDisplaySyncActive(_ active: Bool) {
        wakeCondition.lock()
        displaySyncActive = active
        if active {
            hasPendingDisplayTick = true
        }
        wakeCondition.signal()
        wakeCondition.unlock()
    }

    public func notifyDisplayVSync() {
        wakeCondition.lock()
        hasPendingDisplayTick = true
        wakeCondition.signal()
        wakeCondition.unlock()
    }

    private func enqueue(_ command: Command) {
        commandQueue.withLock { $0.append(command) }
        wakeCondition.lock()
        hasPendingCommands = true
        wakeCondition.signal()
        wakeCondition.unlock()
    }

    private func applyPlayback(_ state: PlaybackState, to engine: ProjectMOffscreenEngine) {
        engine.setPresetLocked(state.isPresetLocked)
        engine.setPresetDuration(state.presetDurationSec)
        engine.setSoftCutDuration(state.softCutDurationSec)
        engine.setBeatSensitivity(Float(state.beatSensitivity))
        engine.setHardCutEnabled(state.hardCutEnabled)
        engine.setHardCutSensitivity(Float(state.hardCutSensitivity))
        engine.setHardCutDuration(state.hardCutDurationSec)
        engine.setMeshSize(width: state.meshWidth, height: state.meshHeight)
    }

    private func armHeadlessPacer(fps: Double) {
        let clamped = max(1.0, min(fps, 120.0))
        if pacerTimer != nil && abs(pacerArmedFPS - clamped) < 0.01 {
            return
        }
        disarmHeadlessPacer()
        let intervalNanos = max(1_000_000, Int((1_000_000_000.0 / clamped).rounded()))
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: pacerQueue)
        timer.schedule(
            deadline: .now() + .nanoseconds(intervalNanos),
            repeating: .nanoseconds(intervalNanos),
            leeway: .nanoseconds(500_000)
        )
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.wakeCondition.lock()
            self.hasPendingTimerTick = true
            self.wakeCondition.signal()
            self.wakeCondition.unlock()
        }
        timer.resume()
        pacerTimer = timer
        pacerArmedFPS = clamped
    }

    private func disarmHeadlessPacer() {
        if let timer = pacerTimer {
            timer.cancel()
            pacerTimer = nil
            pacerArmedFPS = 0
        }
        wakeCondition.lock()
        hasPendingTimerTick = false
        wakeCondition.unlock()
    }

    /// Waits on `wakeCondition` until `predicate()` is true or `timeoutSeconds` elapses monotonically.
    /// Immune to wall-clock NTP/DST jumps.
    private func waitMonotonicLocked(timeoutSeconds: Double, until predicate: () -> Bool) {
        let timeoutNanos = UInt64(max(0.001, timeoutSeconds) * 1_000_000_000.0)
        let deadlineNanos = DispatchTime.now().uptimeNanoseconds &+ timeoutNanos
        while !predicate() {
            let nowNanos = DispatchTime.now().uptimeNanoseconds
            if nowNanos >= deadlineNanos {
                break
            }
            let remainingSec = Double(deadlineNanos &- nowNanos) / 1_000_000_000.0
            wakeCondition.wait(until: Date(timeIntervalSinceNow: min(remainingSec, 0.05)))
        }
    }

    private func renderThreadMain(
        initSemaphore: DispatchSemaphore,
        initErrorBox: InitErrorBox
    ) {
        defer {
            disarmHeadlessPacer()
        }

        let engine: ProjectMOffscreenEngine
        do {
            engine = try ProjectMOffscreenEngine(width: initialWidth, height: initialHeight)
        } catch {
            initErrorBox.set(String(describing: error))
            initSemaphore.signal()
            return
        }

        engine.setFPS(max(1, Int(initialFPS.rounded())))
        engine.setPresetFailedHandler { [weak self] filename, message in
            self?.callbacksBox.withLock { $0.onPresetSwitchFailed }?(filename, message)
        }
        engine.setPresetRequestedHandler { [weak self] isHardCut in
            self?.callbacksBox.withLock { $0.onPresetSwitchRequested }?(isHardCut)
        }
        surfacePool.updateSurfaces(from: engine)
        initSemaphore.signal()

        var targetFPS: Double = initialFPS
        var isPaused = false
        var isIdle = false
        var emittedIdleMetrics = false
        var shouldStop = false
        var scratchPCM = [Float](repeating: 0, count: 2_048 * 2)
        let scratchSilence = [Float](repeating: 0, count: 2_048 * 2)

        // Metrics tracking
        var framesInWindow = 0
        var droppedFrames = 0
        var gpuMsAccum: Double = 0
        var lastMetricsTime = DispatchTime.now().uptimeNanoseconds

        while !shouldStop {
            // Drain queued control commands and clear wake flag
            wakeCondition.lock()
            hasPendingCommands = false
            wakeCondition.unlock()

            let commands = commandQueue.withLock { queue -> [Command] in
                if queue.isEmpty { return [] }
                let copy = queue
                queue.removeAll(keepingCapacity: true)
                return copy
            }

            let wasInactive = isPaused || isIdle
            var pendingResize: (width: Int, height: Int)?
            for cmd in commands {
                switch cmd {
                case .loadPreset(let path, let smooth):
                    engine.loadPreset(at: path, smoothTransition: smooth)
                case .setPlayback(let playback):
                    isPaused = playback.isPaused
                    applyPlayback(playback, to: engine)
                case .resize(let w, let h):
                    pendingResize = (width: max(16, w), height: max(16, h))
                case .setTargetFPS(let fps):
                    targetFPS = fps
                    engine.setFPS(max(1, Int(fps.rounded())))
                case .setPaused(let paused):
                    isPaused = paused
                case .setIdle(let idle):
                    isIdle = idle
                    if !idle {
                        emittedIdleMetrics = false
                    }
                case .stop:
                    shouldStop = true
                }
            }

            if shouldStop { break }

            if wasInactive && !(isPaused || isIdle) {
                ringBuffer.requestReset()
            }

            if let targetSize = pendingResize,
               (targetSize.width != engine.width || targetSize.height != engine.height) {
                do {
                    try engine.resize(width: targetSize.width, height: targetSize.height)
                    try engine.render(intoSlot: 0)
                    surfacePool.updateSurfaces(from: engine, initialPublishedSlot: 0)
                } catch {
                    callbacksBox.withLock { $0.onError }?("Resize failed: \(error)")
                }
            }

            if isPaused || isIdle {
                disarmHeadlessPacer()
                if isIdle && !emittedIdleMetrics {
                    let receiverCount = callbacksBox.withLock { $0.ndiReceiverCountProvider }?() ?? 0
                    let idleMetrics = RenderMetrics(
                        renderFps: 0,
                        gpuFrameMs: 0,
                        ndiReceiverCount: receiverCount,
                        droppedFrames: droppedFrames
                    )
                    callbacksBox.withLock { $0.onMetrics }?(idleMetrics)
                    framesInWindow = 0
                    gpuMsAccum = 0
                    emittedIdleMetrics = true
                }
                wakeCondition.lock()
                while !hasPendingCommands {
                    wakeCondition.wait()
                }
                wakeCondition.unlock()
                lastMetricsTime = DispatchTime.now().uptimeNanoseconds
                continue
            }

            // Drain PCM from lock-free ring buffer (up to 4 chunks = 8,192 frames/tick for 96–192 kHz streams).
            // Deliver clean pre-AGC audio (or silence when muted) to `onProcessedPCM` before running `AudioRouter`.
            let sr = sampleRateBox.withLock { $0 }
            let maxFrames = scratchPCM.count / 2
            let isMuted = audioRouter.settings.isMuted
            let pcmCallback = callbacksBox.withLock { $0.onProcessedPCM }
            var lastLevels: AudioLevels?
            for _ in 0..<4 {
                let readFrames = scratchPCM.withUnsafeMutableBufferPointer { buf -> Int in
                    guard let base = buf.baseAddress else { return 0 }
                    return ringBuffer.readInterleavedStereo(into: base, maxFrames: maxFrames)
                }
                guard readFrames > 0 else { break }

                let computedLevels = scratchPCM.withUnsafeMutableBufferPointer { buf -> AudioLevels in
                    guard let base = buf.baseAddress else { return .silent }
                    if let pcmCallback {
                        if isMuted {
                            scratchSilence.withUnsafeBufferPointer { silBuf in
                                guard let silBase = silBuf.baseAddress else { return }
                                pcmCallback(silBase, readFrames, sr)
                            }
                        } else {
                            pcmCallback(base, readFrames, sr)
                        }
                    }
                    let computed = audioRouter.process(samples: base, frameCount: readFrames, sampleRate: sr)
                    engine.addPCMStereo(base, frameCount: readFrames)
                    return computed
                }
                lastLevels = computedLevels
                if readFrames < maxFrames {
                    break
                }
            }

            let levels = lastLevels ?? .silent

            let nowForLevels = DispatchTime.now().uptimeNanoseconds
            if audioRouter.shouldEmitLevels(nowNanos: nowForLevels) {
                callbacksBox.withLock { $0.onAudioLevels }?(levels)
            }

            // Render directly into next free IOSurface slot not held by Metal GPU readers.
            // Measure pure GL render time separately from NDI fan-out dispatch overhead.
            if let writeSlot = surfacePool.claimWritableSlot(timeoutSeconds: 0.05) {
                let renderStart = DispatchTime.now().uptimeNanoseconds
                do {
                    try engine.render(intoSlot: writeSlot)
                    let renderEnd = DispatchTime.now().uptimeNanoseconds
                    surfacePool.publish(slot: writeSlot)
                    callbacksBox.withLock { $0.onFramePublished }?()
                    gpuMsAccum += Double(renderEnd &- renderStart) / 1_000_000.0
                    framesInWindow += 1
                } catch {
                    surfacePool.abandonWriteSlot(writeSlot)
                    callbacksBox.withLock { $0.onError }?("Render failed: \(error)")
                }
            } else {
                droppedFrames += 1
            }

            // Metrics callback at 1 Hz
            let nowMetrics = DispatchTime.now().uptimeNanoseconds
            if nowMetrics &- lastMetricsTime >= 1_000_000_000 {
                let elapsedSec = Double(nowMetrics &- lastMetricsTime) / 1_000_000_000.0
                let fps = Double(framesInWindow) / max(elapsedSec, 0.001)
                let avgMs = gpuMsAccum / Double(max(framesInWindow, 1))
                if framesInWindow > 0 {
                    let targetInt = max(1, Int(targetFPS.rounded()))
                    let floorFPS = min(15, targetInt)
                    engine.setFPS(min(targetInt, max(floorFPS, Int(fps.rounded()))))
                }
                let receiverCount = callbacksBox.withLock { $0.ndiReceiverCountProvider }?() ?? 0
                let metrics = RenderMetrics(
                    renderFps: fps,
                    gpuFrameMs: avgMs,
                    ndiReceiverCount: receiverCount,
                    droppedFrames: droppedFrames
                )
                callbacksBox.withLock { $0.onMetrics }?(metrics)
                framesInWindow = 0
                gpuMsAccum = 0
                lastMetricsTime = nowMetrics
            }

            // Frame pacing: couple to display VSync ticks when visualizer is visible and compatible,
            // or a strict DispatchSourceTimer in headless / mixed-FPS NDI modes.
            let frameBudgetNanos = UInt64(1_000_000_000.0 / max(1.0, targetFPS))
            wakeCondition.lock()
            let syncActive = displaySyncActive
            if hasPendingCommands {
                wakeCondition.unlock()
                continue
            }
            wakeCondition.unlock()

            if syncActive {
                disarmHeadlessPacer()
                wakeCondition.lock()
                let fallbackTimeout = max(Double(frameBudgetNanos) * 2.0 / 1_000_000_000.0, 0.045)
                waitMonotonicLocked(timeoutSeconds: fallbackTimeout) {
                    hasPendingDisplayTick || hasPendingCommands || !displaySyncActive
                }
                // Only consume the display tick if it actually fired (preserve tick across command wakes).
                if hasPendingDisplayTick {
                    hasPendingDisplayTick = false
                }
                wakeCondition.unlock()
            } else {
                armHeadlessPacer(fps: targetFPS)
                wakeCondition.lock()
                let fallbackTimeout = max(Double(frameBudgetNanos) * 3.0 / 1_000_000_000.0, 0.05)
                waitMonotonicLocked(timeoutSeconds: fallbackTimeout) {
                    hasPendingTimerTick || hasPendingCommands || displaySyncActive
                }
                if hasPendingTimerTick {
                    hasPendingTimerTick = false
                }
                wakeCondition.unlock()
            }
        }
    }
}
