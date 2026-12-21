import AcidScopeAudio
import AcidScopeProtocol
import Foundation
import Synchronization

/// Dedicated OpenGL Render Thread owning `ProjectMOffscreenEngine` exclusively.
/// Drains PCM from `LockFreeAudioRingBuffer`, runs `AudioRouter`, processes queued control commands,
/// renders into triple-buffered `IOSurface`s, and publishes completed slots to `IOSurfacePool`.
public final class RenderCoordinator: @unchecked Sendable {
    private enum Command: Sendable {
        case loadPreset(path: String, smooth: Bool)
        case setPlayback(PlaybackState)
        case resize(width: Int, height: Int)
        case setTargetFPS(Int)
        case setPaused(Bool)
        case stop
    }

    private struct Callbacks: Sendable {
        var onAudioLevels: (@Sendable (AudioLevels) -> Void)?
        var onMetrics: (@Sendable (RenderMetrics) -> Void)?
        var onPresetSwitchFailed: (@Sendable (String, String) -> Void)?
        var onPresetSwitchRequested: (@Sendable (Bool) -> Void)?
        var onError: (@Sendable (String) -> Void)?
    }

    public let surfacePool: IOSurfacePool
    public let ringBuffer: LockFreeAudioRingBuffer
    public let audioRouter: AudioRouter

    private let commandQueue = Mutex<[Command]>([])
    private let callbacksBox = Mutex<Callbacks>(Callbacks())
    private let lifecycleLock = Mutex<ThreadState>(ThreadState())
    private let sampleRateBox = Mutex<Double>(48_000.0)
    private let initSemaphore = DispatchSemaphore(value: 0)
    private let exitSemaphore = DispatchSemaphore(value: 0)
    private let initErrorBox = Mutex<String?>(nil)

    private struct ThreadState: @unchecked Sendable {
        var thread: Thread?
        var isRunning: Bool = false
    }

    private let initialWidth: Int
    private let initialHeight: Int
    private let initialFPS: Int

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
        self.initialFPS = max(1, min(targetFPS, 120))
    }

    deinit {
        stop()
    }

    public func setAudioSampleRate(_ sampleRate: Double) {
        sampleRateBox.withLock { $0 = max(8_000.0, sampleRate) }
    }

    /// Starts the dedicated GL render thread and waits for context initialization.
    public func start() throws {
        let alreadyRunning = lifecycleLock.withLock { state -> Bool in
            if state.isRunning { return true }
            state.isRunning = true
            return false
        }
        if alreadyRunning { return }

        initErrorBox.withLock { $0 = nil }
        let thread = Thread { [weak self] in
            self?.renderThreadMain()
        }
        thread.name = "com.acidscope.render.gl"
        thread.qualityOfService = .userInteractive
        lifecycleLock.withLock { $0.thread = thread }
        thread.start()

        initSemaphore.wait()
        if let err = initErrorBox.withLock({ $0 }) {
            lifecycleLock.withLock {
                $0.thread = nil
                $0.isRunning = false
            }
            throw ProjectMEngineError.initializationFailed(err)
        }
    }

    /// Signals the render thread to stop and synchronously waits for GL cleanup.
    public func stop() {
        let shouldWait = lifecycleLock.withLock { state -> Bool in
            guard state.isRunning else { return false }
            return true
        }
        guard shouldWait else { return }

        enqueue(.stop)
        exitSemaphore.wait()
        lifecycleLock.withLock { state in
            state.thread = nil
            state.isRunning = false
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
        enqueue(.setTargetFPS(max(1, min(fps, 120))))
    }

    public func setPaused(_ paused: Bool) {
        enqueue(.setPaused(paused))
    }

    private func enqueue(_ command: Command) {
        commandQueue.withLock { $0.append(command) }
    }

    private func applyPlayback(_ state: PlaybackState, to engine: ProjectMOffscreenEngine) {
        engine.setPresetLocked(state.isPresetLocked)
        engine.setPresetDuration(state.presetDurationSec)
        engine.setSoftCutDuration(state.softCutDurationSec)
        engine.setBeatSensitivity(Float(state.beatSensitivity))
        engine.setHardCutEnabled(state.hardCutEnabled)
        engine.setMeshSize(width: state.meshWidth, height: state.meshHeight)
    }

    private func renderThreadMain() {
        defer { exitSemaphore.signal() }

        let engine: ProjectMOffscreenEngine
        do {
            engine = try ProjectMOffscreenEngine(width: initialWidth, height: initialHeight)
        } catch {
            initErrorBox.withLock { $0 = String(describing: error) }
            initSemaphore.signal()
            return
        }

        engine.setFPS(initialFPS)
        engine.setPresetFailedHandler { [weak self] filename, message in
            self?.callbacksBox.withLock { $0.onPresetSwitchFailed }?(filename, message)
        }
        engine.setPresetRequestedHandler { [weak self] isHardCut in
            self?.callbacksBox.withLock { $0.onPresetSwitchRequested }?(isHardCut)
        }
        surfacePool.updateSurfaces(from: engine)
        initSemaphore.signal()

        var targetFPS = initialFPS
        var isPaused = false
        var shouldStop = false
        var scratchPCM = [Float](repeating: 0, count: 2_048 * 2)

        // Metrics tracking
        var framesInWindow = 0
        var droppedFrames = 0
        var gpuMsAccum: Double = 0
        var lastMetricsTime = DispatchTime.now().uptimeNanoseconds

        while !shouldStop {
            let frameStart = DispatchTime.now().uptimeNanoseconds

            // Drain queued control commands
            let commands = commandQueue.withLock { queue -> [Command] in
                if queue.isEmpty { return [] }
                let copy = queue
                queue.removeAll(keepingCapacity: true)
                return copy
            }

            for cmd in commands {
                switch cmd {
                case .loadPreset(let path, let smooth):
                    engine.loadPreset(at: path, smoothTransition: smooth)
                case .setPlayback(let playback):
                    isPaused = playback.isPaused
                    applyPlayback(playback, to: engine)
                case .resize(let w, let h):
                    if w != engine.width || h != engine.height {
                        do {
                            try engine.resize(width: w, height: h)
                            surfacePool.updateSurfaces(from: engine)
                        } catch {
                            callbacksBox.withLock { $0.onError }?("Resize failed: \(error)")
                        }
                    }
                case .setTargetFPS(let fps):
                    targetFPS = fps
                    engine.setFPS(fps)
                case .setPaused(let paused):
                    isPaused = paused
                case .stop:
                    shouldStop = true
                }
            }

            if shouldStop { break }

            if isPaused {
                Thread.sleep(forTimeInterval: 0.033)
                continue
            }

            // Drain PCM from lock-free ring buffer and run AudioRouter conditioning
            let sr = sampleRateBox.withLock { $0 }
            let maxFrames = scratchPCM.count / 2
            let readFrames = scratchPCM.withUnsafeMutableBufferPointer { buf -> Int in
                guard let base = buf.baseAddress else { return 0 }
                return ringBuffer.readInterleavedStereo(into: base, maxFrames: maxFrames)
            }

            let levels: AudioLevels
            if readFrames > 0 {
                levels = scratchPCM.withUnsafeMutableBufferPointer { buf -> AudioLevels in
                    guard let base = buf.baseAddress else {
                        return AudioLevels(rmsL: 0, rmsR: 0, peakL: 0, peakR: 0, bass: 0, mid: 0, treble: 0, isSilent: true)
                    }
                    return audioRouter.process(samples: base, frameCount: readFrames, sampleRate: sr)
                }
                engine.addPCMStereo(Array(scratchPCM.prefix(readFrames * 2)))
            } else {
                levels = AudioLevels(rmsL: 0, rmsR: 0, peakL: 0, peakR: 0, bass: 0, mid: 0, treble: 0, isSilent: true)
            }

            let nowForLevels = DispatchTime.now().uptimeNanoseconds
            if audioRouter.shouldEmitLevels(nowNanos: nowForLevels) {
                callbacksBox.withLock { $0.onAudioLevels }?(levels)
            }

            // Render directly into next triple-buffered IOSurface slot
            let renderStart = DispatchTime.now().uptimeNanoseconds
            do {
                let slot = try engine.renderNextSlot()
                surfacePool.publish(slot: slot)
            } catch {
                callbacksBox.withLock { $0.onError }?("Render failed: \(error)")
            }
            let renderEnd = DispatchTime.now().uptimeNanoseconds
            gpuMsAccum += Double(renderEnd &- renderStart) / 1_000_000.0
            framesInWindow += 1

            // Metrics callback at 1 Hz
            if renderEnd &- lastMetricsTime >= 1_000_000_000 {
                let elapsedSec = Double(renderEnd &- lastMetricsTime) / 1_000_000_000.0
                let fps = Double(framesInWindow) / max(elapsedSec, 0.001)
                let avgMs = gpuMsAccum / Double(max(framesInWindow, 1))
                engine.setFPS(max(1, Int(fps.rounded())))
                let metrics = RenderMetrics(
                    renderFps: fps,
                    gpuFrameMs: avgMs,
                    ndiReceiverCount: 0,
                    droppedFrames: droppedFrames
                )
                callbacksBox.withLock { $0.onMetrics }?(metrics)
                framesInWindow = 0
                gpuMsAccum = 0
                lastMetricsTime = renderEnd
            }

            // Frame pacing
            let frameBudgetNanos = UInt64(1_000_000_000 / max(1, targetFPS))
            let elapsedNanos = DispatchTime.now().uptimeNanoseconds &- frameStart
            if elapsedNanos < frameBudgetNanos {
                let sleepSec = Double(frameBudgetNanos - elapsedNanos) / 1_000_000_000.0
                if sleepSec > 0.0005 {
                    Thread.sleep(forTimeInterval: sleepSec)
                }
            } else if elapsedNanos > frameBudgetNanos * 2 {
                droppedFrames += 1
            }
        }
    }
}
