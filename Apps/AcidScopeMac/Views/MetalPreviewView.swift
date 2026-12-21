import AcidScopeRender
import MetalKit
import SwiftUI

struct MetalPreviewView: NSViewRepresentable {
    let surfacePool: IOSurfacePool?
    let scalingMode: AspectScalingMode
    let targetFPS: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(surfacePool: surfacePool, scalingMode: scalingMode)
    }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        view.device = surfacePool?.device ?? MTLCreateSystemDefaultDevice()
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.preferredFramesPerSecond = max(15, min(targetFPS, 120))
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.delegate = context.coordinator.renderer
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        nsView.preferredFramesPerSecond = max(15, min(targetFPS, 120))
        context.coordinator.renderer?.scalingMode = scalingMode
    }

    @MainActor
    final class Coordinator {
        let renderer: MetalDisplayRenderer?

        init(surfacePool: IOSurfacePool?, scalingMode: AspectScalingMode) {
            if let surfacePool {
                self.renderer = MetalDisplayRenderer(surfacePool: surfacePool, scalingMode: scalingMode)
            } else {
                self.renderer = nil
            }
        }
    }
}
