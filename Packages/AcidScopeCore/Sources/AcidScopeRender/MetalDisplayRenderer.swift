import AppKit
import Foundation
import Metal
import MetalKit
import Synchronization

public enum AspectScalingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case aspectFill
    case aspectFit
    case stretch

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .aspectFill: return "Fill"
        case .aspectFit: return "Fit"
        case .stretch: return "Stretch"
        }
    }
}

/// Zero-copy Metal renderer displaying `IOSurfacePool`'s latest `MTLTexture` inside any `MTKView`.
/// Shares `MetalRenderContext` across Control mini-preview & Visualizer Window, applies fragment-space
/// aspect scaling (`loadAction = .dontCare` on Apple Silicon TBDR), and skips redundant GPU draws
/// when the published frame, drawable size, and scaling mode are unchanged.
public final class MetalDisplayRenderer: NSObject, MTKViewDelegate, @unchecked Sendable {
    private struct Uniforms {
        var uvScale: SIMD2<Float>
    }

    private struct PresentedKey: Equatable, Sendable {
        let generation: UInt64
        let slot: Int
        let frameSequence: UInt64
        let drawableWidth: Int
        let drawableHeight: Int
        let scalingMode: AspectScalingMode
    }

    private struct State: Sendable {
        var scalingMode: AspectScalingMode
        var lastPresented: PresentedKey?
    }

    private let surfacePool: IOSurfacePool
    private let renderContext: MetalRenderContext?
    private let pipelineState: MTLRenderPipelineState?
    private let stateBox: Mutex<State>
    private let inFlightSemaphore = DispatchSemaphore(value: 3)
    private let onDrawableSizeChanged: (@MainActor @Sendable (CGSize, NSScreen?) -> Void)?
    private let onDidPresentFrame: (@Sendable () -> Void)?

    public var scalingMode: AspectScalingMode {
        get { stateBox.withLock { $0.scalingMode } }
        set {
            stateBox.withLock { state in
                if state.scalingMode != newValue {
                    state.scalingMode = newValue
                    state.lastPresented = nil
                }
            }
        }
    }

    public init(
        surfacePool: IOSurfacePool,
        scalingMode: AspectScalingMode = .aspectFill,
        onDrawableSizeChanged: (@MainActor @Sendable (CGSize, NSScreen?) -> Void)? = nil,
        onDidPresentFrame: (@Sendable () -> Void)? = nil
    ) {
        self.surfacePool = surfacePool
        self.stateBox = Mutex(State(scalingMode: scalingMode, lastPresented: nil))
        self.onDrawableSizeChanged = onDrawableSizeChanged
        self.onDidPresentFrame = onDidPresentFrame
        let ctx = MetalRenderContext.shared(for: surfacePool.device)
        self.renderContext = ctx
        self.pipelineState = ctx?.displayPipeline()
        super.init()
    }

    public func invalidatePresentedFrame() {
        stateBox.withLock { $0.lastPresented = nil }
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        invalidatePresentedFrame()
        if size.width >= 16 && size.height >= 16 {
            onDrawableSizeChanged?(size, view.window?.screen)
        }
    }

    public func draw(in view: MTKView) {
        let drawableW = Int(view.drawableSize.width.rounded())
        let drawableH = Int(view.drawableSize.height.rounded())
        guard drawableW >= 1 && drawableH >= 1 else {
            return
        }

        // Fast-path skip when the exact same frame, size, and scaling mode was already presented
        // (saves GPU power when paused or when display refresh exceeds render FPS).
        let currentMode = stateBox.withLock { $0.scalingMode }
        let peekLease = surfacePool.acquireLatestTexture()
        let key = PresentedKey(
            generation: peekLease?.generation ?? 0,
            slot: peekLease?.slot ?? -1,
            frameSequence: peekLease?.frameSequence ?? 0,
            drawableWidth: drawableW,
            drawableHeight: drawableH,
            scalingMode: currentMode
        )

        let isUnchanged = stateBox.withLock { $0.lastPresented == key }
        if isUnchanged {
            peekLease?.release()
            // Still notify VSync callback so RenderCoordinator keeps ticking when display-synced.
            onDidPresentFrame?()
            return
        }

        guard inFlightSemaphore.wait(timeout: .now()) == .success else {
            peekLease?.release()
            return
        }

        var committed = false
        let lease = peekLease
        let semaphore = inFlightSemaphore
        defer {
            if !committed {
                lease?.release()
                semaphore.signal()
            }
        }

        guard let drawable = view.currentDrawable,
              let rpd = view.currentRenderPassDescriptor,
              let renderContext,
              let commandBuffer = renderContext.commandQueue.makeCommandBuffer() else {
            return
        }

        if let activeLease = lease {
            // Fullscreen triangle covers the entire drawable, so .dontCare skips the TBDR tile clear.
            rpd.colorAttachments[0].loadAction = .dontCare
            rpd.colorAttachments[0].storeAction = .store

            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else {
                return
            }
            encode(
                into: encoder,
                texture: activeLease.texture,
                sourceWidth: activeLease.width,
                sourceHeight: activeLease.height,
                targetSize: view.drawableSize,
                mode: currentMode
            )
            encoder.endEncoding()
        } else {
            rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            rpd.colorAttachments[0].loadAction = .clear
            rpd.colorAttachments[0].storeAction = .store
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else {
                return
            }
            encoder.endEncoding()
        }

        let completedLease = lease
        commandBuffer.addCompletedHandler { _ in
            completedLease?.release()
            semaphore.signal()
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
        committed = true

        stateBox.withLock { $0.lastPresented = key }
        onDidPresentFrame?()
    }

    @discardableResult
    func encode(
        into encoder: MTLRenderCommandEncoder,
        texture: MTLTexture,
        sourceWidth: Int,
        sourceHeight: Int,
        targetSize: CGSize,
        mode: AspectScalingMode? = nil
    ) -> Bool {
        guard let pipelineState, let samplerState = renderContext?.linearSampler else { return false }
        let effectiveMode = mode ?? scalingMode
        let uvScale = MetalUYVYConverter.computeUVScale(
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            outWidth: max(1, Int(targetSize.width.rounded())),
            outHeight: max(1, Int(targetSize.height.rounded())),
            scalingMode: effectiveMode
        )
        var uniforms = Uniforms(uvScale: uvScale)

        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentTexture(texture, index: 0)
        encoder.setFragmentSamplerState(samplerState, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.size, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        return true
    }
}
