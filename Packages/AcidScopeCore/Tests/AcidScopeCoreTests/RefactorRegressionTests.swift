import AcidScopeAudio
import AcidScopeControl
@testable import AcidScopePresets
import AcidScopeProtocol
import AcidScopeRender
import CoreAudio
import Foundation
import Synchronization
import Testing

struct RefactorRegressionTests {
    // MARK: - Ring Buffer Full-Peak & Wraparound

    @Test func ringBufferReportsPeakEvenWhenFull() {
        let rb = LockFreeAudioRingBuffer(capacityFrames: 8)
        // Fill buffer completely (capacity 8)
        let fill = [Float](repeating: 0.1, count: 16)
        fill.withUnsafeBufferPointer { ptr in
            rb.writeInterleavedStereo(ptr.baseAddress!, frameCount: 8)
        }
        #expect(rb.availableFrames == 8)

        // Now write a loud 4-channel AudioBufferList while buffer is full (toWrite == 0).
        // Must still return the true peak amplitude so SilenceWatchdog never false-triggers.
        var samples: [Float] = [0.0, 0.0, 0.75, -0.85, 0.0, 0.0, 0.2, 0.3]
        let peak: Float = samples.withUnsafeMutableBytes { rawBuf in
            var abl = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 4,
                    mDataByteSize: UInt32(rawBuf.count),
                    mData: rawBuf.baseAddress
                )
            )
            return rb.writeAudioBufferList(&abl, frameCount: 2, channelOffset: 2)
        }
        #expect(abs(peak - 0.85) < 1e-5)
    }

    @Test func ringBufferPlanarAndMonoWrapAroundBoundaryAccurately() {
        let rb = LockFreeAudioRingBuffer(capacityFrames: 8)
        let dummy = [Float](repeating: 0, count: 12)
        var scratch = [Float](repeating: 0, count: 16)
        // Advance write/read cursor to slot 6 so next 5-frame write wraps across slot 7 -> 0
        dummy.withUnsafeBufferPointer { rb.writeInterleavedStereo($0.baseAddress!, frameCount: 6) }
        _ = scratch.withUnsafeMutableBufferPointer { rb.readInterleavedStereo(into: $0.baseAddress!, maxFrames: 6) }

        let left: [Float] = [1, 2, 3, 4, 5]
        let right: [Float] = [-1, -2, -3, -4, -5]
        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                rb.writePlanarStereo(left: l.baseAddress!, right: r.baseAddress!, frameCount: 5)
            }
        }
        let readCount = scratch.withUnsafeMutableBufferPointer { rb.readInterleavedStereo(into: $0.baseAddress!, maxFrames: 8) }
        #expect(readCount == 5)
        for i in 0..<5 {
            #expect(scratch[i * 2] == left[i])
            #expect(scratch[i * 2 + 1] == right[i])
        }
    }

    // MARK: - AudioRouter AGC Clipping & Sample-Rate Invariance

    @Test func audioRouterAGCAttenuatesClippingSignalProperly() {
        let router = AudioRouter(initialSettings: AudioSettings(gainDb: 0, agcEnabled: true, isMuted: false))

        // First drive AGC up on a quiet signal
        var quiet = [Float](repeating: 0.04, count: 1024 * 2)
        for _ in 0..<30 {
            quiet.withUnsafeMutableBufferPointer {
                _ = router.process(samples: $0.baseAddress!, frameCount: 1024, sampleRate: 48_000)
            }
        }

        // Now hit it with a hot full-scale signal (RMS = 0.9, well above -12 dBFS target ~0.251).
        // Previously, clamping before AGC RMS measurement caused clipped signals to fail to attenuate.
        var lastPeak: Double = 1.0
        for _ in 0..<40 {
            var loud = [Float](repeating: 0.9, count: 1024 * 2)
            let levels = loud.withUnsafeMutableBufferPointer {
                router.process(samples: $0.baseAddress!, frameCount: 1024, sampleRate: 48_000)
            }
            lastPeak = levels.peakL
        }
        #expect(lastPeak < 0.55, "AGC must attenuate hot signals down toward target RMS instead of pinning at 1.0 (got \(lastPeak))")
    }

    @Test func audioRouterAGCIsChunkSizeInvariant() {
        let routerSmall = AudioRouter(initialSettings: AudioSettings(gainDb: 0, agcEnabled: true, isMuted: false))
        let routerLarge = AudioRouter(initialSettings: AudioSettings(gainDb: 0, agcEnabled: true, isMuted: false))

        // Feed exact same total duration (4800 frames = 100ms at 48kHz) in 480-frame vs 2400-frame chunks
        for _ in 0..<10 {
            var chunk = [Float](repeating: 0.05, count: 480 * 2)
            _ = chunk.withUnsafeMutableBufferPointer {
                routerSmall.process(samples: $0.baseAddress!, frameCount: 480, sampleRate: 48_000)
            }
        }
        for _ in 0..<2 {
            var chunk = [Float](repeating: 0.05, count: 2400 * 2)
            _ = chunk.withUnsafeMutableBufferPointer {
                routerLarge.process(samples: $0.baseAddress!, frameCount: 2400, sampleRate: 48_000)
            }
        }

        var probeSmall = [Float](repeating: 0.05, count: 256 * 2)
        var probeLarge = [Float](repeating: 0.05, count: 256 * 2)
        let lvlSmall = probeSmall.withUnsafeMutableBufferPointer {
            routerSmall.process(samples: $0.baseAddress!, frameCount: 256, sampleRate: 48_000)
        }
        let lvlLarge = probeLarge.withUnsafeMutableBufferPointer {
            routerLarge.process(samples: $0.baseAddress!, frameCount: 256, sampleRate: 48_000)
        }
        #expect(abs(lvlSmall.rmsL - lvlLarge.rmsL) < 0.05)
    }

    // MARK: - FramePacingPolicy

    @Test func framePacingPolicyRespectsPhysicalRefreshAndBroadcastRates() {
        #expect(FramePacingPolicy.effectiveLocalDisplayFPS(requestedFPS: 120, screenMaximumFPS: 60) == 60.0)
        #expect(FramePacingPolicy.effectiveLocalDisplayFPS(requestedFPS: 60, screenMaximumFPS: 120) == 60.0)

        // 120 Hz display + 60 fps NDI -> exact integer multiple -> display sync OK
        #expect(FramePacingPolicy.shouldUseDisplaySync(
            visualizerVisible: true,
            localEffectiveFPS: 120,
            ndiEnabled: true,
            ndiFPS: 60
        ) == true)

        // 60 Hz display + 59.94 fps NDI -> non-integer divisor -> must disable display sync for cadence
        #expect(FramePacingPolicy.shouldUseDisplaySync(
            visualizerVisible: true,
            localEffectiveFPS: 60,
            ndiEnabled: true,
            ndiFPS: 59.94
        ) == false)

        // 60 Hz display + 59.94 fps NDI -> target FPS locks to 59.94
        let target5994 = FramePacingPolicy.effectiveRenderTargetFPS(
            visualizerVisible: true,
            localEffectiveFPS: 60,
            ndiEnabled: true,
            ndiFPS: 59.94
        )
        #expect(abs(target5994 - 59.94) < 0.01)

        // Broadcast fractions
        #expect(FramePacingPolicy.fpsFraction(for: 59.94) == (60_000, 1_001))
        #expect(FramePacingPolicy.fpsFraction(for: 29.97) == (30_000, 1_001))
        #expect(FramePacingPolicy.fpsFraction(for: 23.976) == (24_000, 1_001))
        #expect(FramePacingPolicy.fpsFraction(for: 60.0) == (60_000, 1_000))
    }

    // MARK: - PresetManager Streaming Pagination & Async Persistence

    @Test func presetManagerStreamingListPageMatchesFullListAndFlushesAsyncStore() throws {
        let presetsDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ThirdParty/Presets", isDirectory: true)
        let storeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-refactor-test-\(UUID().uuidString)")
            .appendingPathComponent("preset-library.json")
        defer { try? FileManager.default.removeItem(at: storeURL.deletingLastPathComponent()) }

        let manager = PresetManager(
            bundledFolder: presetsDir,
            storeURL: storeURL,
            enableFileWatcher: false,
            asyncPersistence: true
        )
        _ = manager.rescan()
        let full = manager.list()
        #expect(full.count >= 10)

        let page1 = manager.listPage(limit: 4, offset: 0)
        let page2 = manager.listPage(limit: 4, offset: 4)
        #expect(page1.totalCount == full.count)
        #expect(page1.items == Array(full[0..<4]))
        #expect(page2.items == Array(full[4..<8]))

        // Mutate favorite with async persistence and verify flush persists cleanly
        let targetId = full[0].id
        _ = manager.setFavorite(id: targetId, isFavorite: true)
        manager.flushPersistence()

        let reloaded = PresetManager(
            bundledFolder: presetsDir,
            storeURL: storeURL,
            enableFileWatcher: false
        )
        _ = reloaded.rescan()
        #expect(reloaded.preset(id: targetId)?.isFavorite == true)
    }

    // MARK: - WebSocketHub Lock-Free Subscriber Presence Flags

    @Test func webSocketHubTracksAtomicChannelSubscriberCounts() async {
        let hub = WebSocketHub()
        #expect(!hub.hasAnySubscribers)
        #expect(!hub.hasAudioLevelsSubscribers)
        #expect(!hub.hasMetricsSubscribers)

        let handle = await hub.registerPending(clientId: "c1")
        #expect(hub.hasAnySubscribers)
        #expect(!hub.hasAudioLevelsSubscribers)
        #expect(!hub.hasMetricsSubscribers)

        await hub.handleIncomingText(#"{"type":"subscribe","channels":["state","audio.levels","metrics"]}"#, connectionId: handle.id)
        #expect(hub.hasAudioLevelsSubscribers)
        #expect(hub.hasMetricsSubscribers)

        await hub.handleIncomingText(#"{"type":"subscribe","channels":["state"]}"#, connectionId: handle.id)
        #expect(!hub.hasAudioLevelsSubscribers)
        #expect(!hub.hasMetricsSubscribers)

        await hub.unregister(connectionId: handle.id)
        #expect(!hub.hasAnySubscribers)
    }

    // MARK: - IOSurfacePool Monotonic frameSequence

    @Test func ioSurfacePoolFrameSequenceAdvancesAcrossMod4SlotWraparound() throws {
        guard let pool = IOSurfacePool() else {
            Issue.record("No Metal device available")
            return
        }
        let engine = try ProjectMOffscreenEngine(width: 64, height: 64)
        try engine.render(intoSlot: 0)
        pool.updateSurfaces(from: engine, initialPublishedSlot: 0)

        guard let initialLease = pool.acquireLatestTexture() else {
            Issue.record("Expected initial texture lease")
            return
        }
        let initialSeq = initialLease.frameSequence
        let initialSlot = initialLease.slot
        initialLease.release()

        var lastSeq = initialSeq
        var wrappedBackToSameSlot = false
        for _ in 0..<8 {
            guard let slot = pool.claimWritableSlot(timeoutSeconds: 0.1) else {
                Issue.record("Expected writable slot")
                return
            }
            pool.publish(slot: slot)
            guard let lease = pool.acquireLatestTexture() else {
                Issue.record("Expected lease after publish")
                return
            }
            #expect(lease.frameSequence > lastSeq)
            if lease.slot == initialSlot && lease.frameSequence > initialSeq {
                wrappedBackToSameSlot = true
            }
            lastSeq = lease.frameSequence
            lease.release()
        }
        #expect(wrappedBackToSameSlot)
    }

    // MARK: - WebSocketHub Snapshot Ordering & ControlAPIServer Rapid Restart

    @Test func webSocketHubDeliversInitialSnapshotBeforeBufferedBroadcasts() async {
        let hub = WebSocketHub()
        let handle = await hub.registerPending(clientId: "c1")

        let updatedPlayback = PlaybackState(isPaused: true, presetDurationSec: 45.0)
        await hub.broadcast(.playbackUpdated(updatedPlayback))

        let snapshot = AppStateSnapshot(
            serverId: "srv-1",
            serverName: "Test",
            playback: PlaybackState(isPaused: false, presetDurationSec: 30.0),
            audio: AudioState(activeSource: .stopped)
        )
        await hub.deliverInitialSnapshot(snapshot, to: handle.id)

        var iterator = handle.stream.makeAsyncIterator()
        let firstRaw = await iterator.next()
        let secondRaw = await iterator.next()
        let decoder = AcidScopeJSONCodec.makeDecoder()

        guard let firstData = firstRaw?.data(using: .utf8),
              let secondData = secondRaw?.data(using: .utf8) else {
            Issue.record("Expected both snapshot and buffered broadcast frames")
            return
        }
        let firstEvent = try? decoder.decode(WebSocketEvent.self, from: firstData)
        let secondEvent = try? decoder.decode(WebSocketEvent.self, from: secondData)

        guard case .stateSnapshot = firstEvent else {
            Issue.record("First event must be state.snapshot, got \(String(describing: firstEvent))")
            return
        }
        guard case .playbackUpdated(let pb) = secondEvent else {
            Issue.record("Second event must be playback.updated, got \(String(describing: secondEvent))")
            return
        }
        #expect(pb.isPaused == true)
        #expect(pb.presetDurationSec == 45.0)
    }

    @Test func controlAPIServerRapidRestartDoesNotRaceOrFail() async throws {
        let hub = WebSocketHub()
        let stubSnapshot = AppStateSnapshot(
            serverId: "srv-restart",
            serverName: "Restart Test",
            audio: AudioState(activeSource: .stopped)
        )
        let handlers = ControlAPIHandlers(
            getHealth: { HealthResponse(serverId: "srv-restart", serverName: "Restart Test", version: "1.0") },
            getState: { stubSnapshot },
            startVisualizer: { _ in stubSnapshot },
            stopVisualizer: { _ in stubSnapshot },
            listPresets: { _, _, _, _, limit, offset in PresetListResponse(items: [], totalCount: 0, limit: limit, offset: offset) },
            selectPreset: { _ in stubSnapshot },
            nextPreset: { _ in stubSnapshot },
            previousPreset: { _ in stubSnapshot },
            randomPreset: { _ in stubSnapshot },
            listPlaylists: { [] },
            setActivePlaylist: { _ in stubSnapshot },
            listTags: { [] },
            patchPlayback: { _ in PlaybackState() },
            setAudioMuted: { _ in AudioState(activeSource: .stopped) },
            fetchSnapshotJPEG: { _ in nil }
        )
        let server = ControlAPIServer(webSocketHub: hub, handlers: handlers)

        async let r1 = try? server.start(host: "127.0.0.1", port: 0)
        async let r2 = try? server.start(host: "127.0.0.1", port: 0)
        async let r3 = try? server.start(host: "127.0.0.1", port: 0)
        _ = await (r1, r2, r3)

        let boundPort = await server.boundPort
        #expect(boundPort != nil && boundPort! > 0)
        await server.stop()
        #expect(await server.boundPort == nil)
    }

    // MARK: - Unified DTO Clamping & NaN Guards

    @Test func protocolDTOClampedHandlesNaNAndUnifiedBounds() {
        let clampedAudio = AudioSettings(
            gainDb: .nan,
            bassSensitivity: .infinity,
            midSensitivity: -.infinity,
            trebleSensitivity: .nan
        ).clamped()
        #expect(clampedAudio.gainDb == 0.0)
        #expect(clampedAudio.bassSensitivity == 1.0)
        #expect(clampedAudio.midSensitivity == 1.0)
        #expect(clampedAudio.trebleSensitivity == 1.0)

        #expect(PlaybackState(presetDurationSec: 2.0).clamped().presetDurationSec == 2.0)
        #expect(PlaybackState(presetDurationSec: 1200.0).clamped().presetDurationSec == 1200.0)
        #expect(PlaybackState(presetDurationSec: .nan, softCutDurationSec: .nan, beatSensitivity: .nan).clamped().presetDurationSec == 30.0)
        #expect(PlaybackState(presetDurationSec: 0.25).clamped().presetDurationSec == 1.0)
        #expect(PlaybackState(presetDurationSec: 9999.0).clamped().presetDurationSec == 3600.0)

        let clampedNDI = NDIVideoState(width: 9999, height: 9999, fps: 10.0).clamped()
        #expect(clampedNDI.fps == 10.0)
        #expect(clampedNDI.width == 7680)
        #expect(clampedNDI.height == 4320)
        #expect(NDIVideoState(fps: .nan).clamped().fps == 60.0)
    }

    // MARK: - PresetStoreWriter Monotonic Generation & Overflow-Safe listPage

    @Test func presetStoreWriterIgnoresStaleGenerationsAndListPageHandlesIntMax() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-writer-test-\(UUID().uuidString)")
        let storeURL = tempDir.appendingPathComponent("preset-library.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let writer = PresetStoreWriter(storeURL: storeURL, asyncMode: true)
        var newer = PresetLibraryStoreData()
        newer.favoriteIds = ["new-fav"]
        var stale = PresetLibraryStoreData()
        stale.favoriteIds = ["old-fav"]

        writer.save(newer, generation: 5)
        writer.save(stale, generation: 3)
        writer.flush()

        let loaded = PresetStore.load(from: storeURL)
        #expect(loaded.favoriteIds == ["new-fav"])

        let presetsDir = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("ThirdParty/Presets", isDirectory: true)
        let manager = PresetManager(bundledFolder: presetsDir, storeURL: storeURL, enableFileWatcher: false)
        _ = manager.rescan()
        let page = manager.listPage(limit: Int.max, offset: 1)
        #expect(page.items.count == max(0, page.totalCount - 1))
    }

    // MARK: - AudioEngineManager Stopped State Callback Guard

    @Test func audioEngineManagerIgnoresInputCallbacksWhenStopped() {
        let manager = AudioEngineManager()
        let sawRateChange = Mutex<Bool>(false)
        let sawDisconnect = Mutex<Bool>(false)
        manager.onSampleRateChanged = { _ in sawRateChange.withLock { $0 = true } }
        manager.onActiveInputDeviceDisconnected = { _ in sawDisconnect.withLock { $0 = true } }

        #expect(manager.activeSource == .stopped)
        manager.inputSource.onSampleRateChanged?(96_000.0)
        manager.inputSource.onActiveDeviceDisconnected?("TestMic")

        #expect(manager.activeSource == .stopped)
        #expect(manager.activeSource.sampleRate == nil)
        #expect(!sawRateChange.withLock { $0 })
        #expect(!sawDisconnect.withLock { $0 })
    }
}
