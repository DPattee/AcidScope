import CProjectMBridge
import Foundation
import IOSurface
import Synchronization

public enum ProjectMEngineError: Error, Sendable {
    case initializationFailed(String)
    case resizeFailed
    case renderFailed
}

public struct ProjectMRenderStats: Equatable, Sendable {
    public let nonBlackPixelCount: Int
    public let maxRGBSum: UInt32
    public let width: Int
    public let height: Int
}

/// Safe Swift wrapper around `CProjectMBridge` managing an offscreen CGLContext,
/// IOSurface-backed FBO, and `libprojectM` v4.2 instance.
public final class ProjectMOffscreenEngine: @unchecked Sendable {
    private struct Handlers: Sendable {
        var presetFailed: (@Sendable (String, String) -> Void)?
        var presetRequested: (@Sendable (Bool) -> Void)?
    }

    private let ctx: OpaquePointer
    private let handlersBox = Mutex<Handlers>(Handlers())

    public static var poolSize: Int { Int(acidscope_pm_get_pool_size()) }

    public var width: Int { Int(acidscope_pm_get_width(ctx)) }
    public var height: Int { Int(acidscope_pm_get_height(ctx)) }
    public var latestSlot: Int { Int(acidscope_pm_get_latest_slot(ctx)) }
    public var generation: UInt64 { acidscope_pm_get_generation(ctx) }

    public var glRenderer: String {
        guard let cStr = acidscope_pm_get_gl_renderer(ctx) else { return "" }
        return String(cString: cStr)
    }

    public var libraryVersion: String {
        guard let cStr = acidscope_pm_get_version(ctx) else { return "" }
        return String(cString: cStr)
    }

    public var ioSurface: IOSurfaceRef? {
        acidscope_pm_get_iosurface(ctx)?.takeUnretainedValue()
    }

    public func ioSurface(at slot: Int) -> IOSurfaceRef? {
        acidscope_pm_get_iosurface_at(ctx, Int32(slot))?.takeUnretainedValue()
    }

    public init(width: Int, height: Int) throws {
        var errorBuffer = [CChar](repeating: 0, count: 512)
        guard let handle = acidscope_pm_create(
            UInt32(max(1, width)),
            UInt32(max(1, height)),
            &errorBuffer,
            errorBuffer.count
        ) else {
            let message = String(decoding: errorBuffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            throw ProjectMEngineError.initializationFailed(message)
        }
        self.ctx = handle
    }

    deinit {
        acidscope_pm_set_preset_failed_callback(ctx, nil, nil)
        acidscope_pm_set_preset_requested_callback(ctx, nil, nil)
        acidscope_pm_destroy(ctx)
    }

    public func setPresetRequestedHandler(_ handler: (@Sendable (Bool) -> Void)?) {
        handlersBox.withLock { $0.presetRequested = handler }
        if handler != nil {
            let unmanaged = Unmanaged.passUnretained(self).toOpaque()
            acidscope_pm_set_preset_requested_callback(ctx, { isHardCut, userData in
                guard let userData else { return }
                let engine = Unmanaged<ProjectMOffscreenEngine>.fromOpaque(userData).takeUnretainedValue()
                let cb = engine.handlersBox.withLock { $0.presetRequested }
                cb?(isHardCut)
            }, unmanaged)
        } else {
            acidscope_pm_set_preset_requested_callback(ctx, nil, nil)
        }
    }

    public func setPresetFailedHandler(_ handler: (@Sendable (String, String) -> Void)?) {
        handlersBox.withLock { $0.presetFailed = handler }
        if handler != nil {
            let unmanaged = Unmanaged.passUnretained(self).toOpaque()
            acidscope_pm_set_preset_failed_callback(ctx, { filename, message, userData in
                guard let userData else { return }
                let engine = Unmanaged<ProjectMOffscreenEngine>.fromOpaque(userData).takeUnretainedValue()
                let name = filename.map { String(cString: $0) } ?? ""
                let msg = message.map { String(cString: $0) } ?? ""
                let cb = engine.handlersBox.withLock { $0.presetFailed }
                cb?(name, msg)
            }, unmanaged)
        } else {
            acidscope_pm_set_preset_failed_callback(ctx, nil, nil)
        }
    }

    public func resize(width: Int, height: Int) throws {
        guard acidscope_pm_resize(ctx, UInt32(max(1, width)), UInt32(max(1, height))) else {
            throw ProjectMEngineError.resizeFailed
        }
    }

    public func loadPreset(at path: String, smoothTransition: Bool = false) {
        acidscope_pm_load_preset_file(ctx, path, smoothTransition)
    }

    public func loadPreset(data: String, smoothTransition: Bool = false) {
        acidscope_pm_load_preset_data(ctx, data, smoothTransition)
    }

    public func addPCMStereo(_ samples: [Float]) {
        let frameCount = UInt32(samples.count / 2)
        guard frameCount > 0 else { return }
        samples.withUnsafeBufferPointer { buffer in
            acidscope_pm_add_pcm_float_stereo(ctx, buffer.baseAddress, frameCount)
        }
    }

    public func addPCMStereo(_ samples: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        acidscope_pm_add_pcm_float_stereo(ctx, samples, UInt32(frameCount))
    }

    public func setFPS(_ fps: Int) {
        acidscope_pm_set_fps(ctx, Int32(fps))
    }

    public func setMeshSize(width: Int, height: Int) {
        acidscope_pm_set_mesh_size(ctx, width, height)
    }

    public func setPresetLocked(_ locked: Bool) {
        acidscope_pm_set_preset_locked(ctx, locked)
    }

    public func setPresetDuration(_ seconds: Double) {
        acidscope_pm_set_preset_duration(ctx, seconds)
    }

    public func setSoftCutDuration(_ seconds: Double) {
        acidscope_pm_set_soft_cut_duration(ctx, seconds)
    }

    public func setBeatSensitivity(_ sensitivity: Float) {
        acidscope_pm_set_beat_sensitivity(ctx, sensitivity)
    }

    public func setHardCutEnabled(_ enabled: Bool) {
        acidscope_pm_set_hard_cut_enabled(ctx, enabled)
    }

    public func setHardCutSensitivity(_ sensitivity: Float) {
        acidscope_pm_set_hard_cut_sensitivity(ctx, sensitivity)
    }

    public func setHardCutDuration(_ seconds: Double) {
        acidscope_pm_set_hard_cut_duration(ctx, seconds)
    }

    public func setAspectCorrection(_ enabled: Bool) {
        acidscope_pm_set_aspect_correction(ctx, enabled)
    }

    public func render(intoSlot slot: Int) throws {
        guard acidscope_pm_render_to_slot(ctx, Int32(slot)) else {
            throw ProjectMEngineError.renderFailed
        }
    }

    @discardableResult
    public func renderNextSlot() throws -> Int {
        let slot = Int(acidscope_pm_render_next_slot(ctx))
        guard slot >= 0 else {
            throw ProjectMEngineError.renderFailed
        }
        return slot
    }

    public func renderFrame() throws {
        guard acidscope_pm_render_frame(ctx) else {
            throw ProjectMEngineError.renderFailed
        }
    }

    public func inspectPixels(threshold: UInt8 = 4) -> ProjectMRenderStats {
        var maxSum: UInt32 = 0
        let count = acidscope_pm_count_non_black_pixels(ctx, threshold, &maxSum)
        return ProjectMRenderStats(
            nonBlackPixelCount: count,
            maxRGBSum: maxSum,
            width: width,
            height: height
        )
    }
}
