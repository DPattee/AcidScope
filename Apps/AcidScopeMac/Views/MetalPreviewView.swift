import AcidScopeRender
import AppKit
import MetalKit
import QuartzCore
import SwiftUI

@MainActor
private final class DisplayLinkProxy: NSObject {
    weak var view: DisplaySyncedMTKView?

    init(view: DisplaySyncedMTKView) {
        self.view = view
    }

    @objc func step(_ link: CADisplayLink) {
        view?.displayLinkFired(link)
    }
}

@MainActor
final class DisplaySyncedMTKView: MTKView {
    var targetFPS: Int = 60 {
        didSet {
            if oldValue != targetFPS {
                updateDisplayLinkFrameRate()
            }
        }
    }
    var onViewportChanged: ((CGSize, NSScreen?) -> Void)?
    var onVisibilityChanged: (@MainActor @Sendable (Bool) -> Void)?

    private var lastReportedVisibility: Bool?
    nonisolated(unsafe) private var displayLink: CADisplayLink?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private lazy var proxy = DisplayLinkProxy(view: self)

    override init(frame frameRect: CGRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device)
        isPaused = true
        enableSetNeedsDisplay = false
        autoResizeDrawable = true
        framebufferOnly = true
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        wantsLayer = true
        configureMetalLayer()
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        displayLink?.invalidate()
        displayLink = nil
        let center = NotificationCenter.default
        for observer in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()
    }

    func configureMetalLayer() {
        guard let metalLayer = layer as? CAMetalLayer else { return }
        metalLayer.displaySyncEnabled = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.presentsWithTransaction = false
        metalLayer.allowsNextDrawableTimeout = true
        metalLayer.isOpaque = true
        if let scale = window?.backingScaleFactor, scale > 0 {
            metalLayer.contentsScale = scale
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObservers()
        configureMetalLayer()
        if let window {
            installWindowObservers(for: window)
            rebuildDisplayLink()
            reportViewportIfValid()
        } else {
            invalidateDisplayLink()
        }
        reportVisibilityIfChanged()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        configureMetalLayer()
        reportViewportIfValid()
    }

    fileprivate func displayLinkFired(_ link: CADisplayLink) {
        guard window != nil,
              !isHiddenOrHasHiddenAncestor,
              bounds.width > 0,
              bounds.height > 0 else {
            return
        }
        draw()
    }

    private func installWindowObservers(for window: NSWindow) {
        let center = NotificationCenter.default
        let screenObs = center.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.configureMetalLayer()
                self.rebuildDisplayLink()
                self.reportViewportIfValid()
            }
        }
        let occlusionObs = center.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateDisplayLinkPauseState()
            }
        }
        let paramsObs = center.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.configureMetalLayer()
                self.rebuildDisplayLink()
                self.reportViewportIfValid()
            }
        }
        observers = [screenObs, occlusionObs, paramsObs]
    }

    private func removeWindowObservers() {
        let center = NotificationCenter.default
        for observer in observers {
            center.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func invalidateDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func effectiveFrameRate() -> Int {
        let screenMax = window?.screen?.maximumFramesPerSecond ?? targetFPS
        if screenMax > 0 {
            return max(15, min(targetFPS, screenMax))
        }
        return max(15, targetFPS)
    }

    private func updateDisplayLinkFrameRate() {
        guard let displayLink else { return }
        let fps = Float(effectiveFrameRate())
        displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)
    }

    private func updateDisplayLinkPauseState() {
        let visible = window?.occlusionState.contains(.visible) ?? false
        displayLink?.isPaused = !visible
        reportVisibilityIfChanged()
    }

    private func reportVisibilityIfChanged() {
        let visible = (window != nil) && (window?.occlusionState.contains(.visible) == true)
        if lastReportedVisibility != visible {
            lastReportedVisibility = visible
            onVisibilityChanged?(visible)
        }
    }

    private func rebuildDisplayLink() {
        invalidateDisplayLink()
        guard window != nil else { return }
        let link = self.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.step(_:)))
        let fps = Float(effectiveFrameRate())
        link.preferredFrameRateRange = CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)
        link.isPaused = !(window?.occlusionState.contains(.visible) ?? false)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func reportViewportIfValid() {
        let size = drawableSize
        if size.width >= 16 && size.height >= 16 {
            onViewportChanged?(size, window?.screen)
        }
    }
}

struct MetalPreviewView: NSViewRepresentable {
    let surfacePool: IOSurfacePool?
    let scalingMode: AspectScalingMode
    let targetFPS: Int
    var onDrawableSizeChanged: (@MainActor @Sendable (CGSize, NSScreen?) -> Void)? = nil
    var onDidPresentFrame: (@Sendable () -> Void)? = nil
    var onVisibilityChanged: (@MainActor @Sendable (Bool) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(
            surfacePool: surfacePool,
            scalingMode: scalingMode,
            onDrawableSizeChanged: onDrawableSizeChanged,
            onDidPresentFrame: onDidPresentFrame
        )
    }

    func makeNSView(context: Context) -> DisplaySyncedMTKView {
        let view = DisplaySyncedMTKView(
            frame: .zero,
            device: surfacePool?.device ?? MTLCreateSystemDefaultDevice()
        )
        view.targetFPS = targetFPS
        view.onViewportChanged = onDrawableSizeChanged
        view.onVisibilityChanged = onVisibilityChanged
        view.delegate = context.coordinator.renderer
        return view
    }

    func updateNSView(_ nsView: DisplaySyncedMTKView, context: Context) {
        nsView.targetFPS = targetFPS
        nsView.onViewportChanged = onDrawableSizeChanged
        nsView.onVisibilityChanged = onVisibilityChanged
        context.coordinator.renderer?.scalingMode = scalingMode
    }

    @MainActor
    final class Coordinator {
        let renderer: MetalDisplayRenderer?

        init(
            surfacePool: IOSurfacePool?,
            scalingMode: AspectScalingMode,
            onDrawableSizeChanged: (@MainActor @Sendable (CGSize, NSScreen?) -> Void)?,
            onDidPresentFrame: (@Sendable () -> Void)?
        ) {
            if let surfacePool {
                self.renderer = MetalDisplayRenderer(
                    surfacePool: surfacePool,
                    scalingMode: scalingMode,
                    onDrawableSizeChanged: onDrawableSizeChanged,
                    onDidPresentFrame: onDidPresentFrame
                )
            } else {
                self.renderer = nil
            }
        }
    }
}
