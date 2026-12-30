import AcidScopeControl
import AcidScopeProtocol
import AcidScopeRender
import AppKit
import SwiftUI

struct RetroHUDOverlayView: View {
    @Bindable var controller: AcidScopeAppController
    @Environment(\.colorScheme) private var systemColorScheme

    var body: some View {
        let palette = AcidScopeTheme.palette(
            for: controller.themeMode,
            appearance: controller.appearanceMode,
            system: systemColorScheme
        )

        VStack {
            Spacer()
            if controller.hudVisible {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(controller.currentPreset?.title ?? "AcidScope")
                            .font(.system(size: 18, weight: .bold, design: .monospaced))
                            .foregroundStyle(palette.accent)
                        HStack(spacing: 10) {
                            Text(controller.currentPreset?.author ?? "Unknown")
                                .foregroundStyle(palette.secondaryAccent)
                            Text("·")
                                .foregroundStyle(palette.secondaryText)
                            Text(controller.activeAudioSource.displayName)
                                .foregroundStyle(palette.hudText.opacity(0.88))
                            if let playlist = controller.activePlaylist {
                                Text("[\(playlist.name)]")
                                    .foregroundStyle(palette.tertiaryAccent)
                            }
                            if controller.playback.isPresetLocked {
                                Text("[LOCK]")
                                    .foregroundStyle(palette.warning)
                            }
                            if controller.audioSettings.isMuted {
                                Text("[MUTE]")
                                    .foregroundStyle(palette.danger)
                            }
                            if controller.ndiVideo.enabled {
                                let label = controller.ndiVideo.receiverCount > 0
                                    ? "[NDI · \(controller.ndiVideo.receiverCount) RX]"
                                    : "[NDI]"
                                Text(label)
                                    .foregroundStyle(palette.accent)
                            }
                        }
                        .font(.system(size: 12, design: .monospaced))
                    }
                    Spacer()
                    HUDMetricsLeaf(
                        telemetry: controller.telemetry,
                        renderWidth: controller.renderWidth,
                        renderHeight: controller.renderHeight,
                        palette: palette
                    )
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(palette.hudBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(palette.hudBorder, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .padding(24)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: controller.hudVisible)
        .allowsHitTesting(false)
        .preferredColorScheme(controller.appearanceMode.preferredColorScheme)
    }
}

private struct HUDMetricsLeaf: View {
    let telemetry: TelemetryStore
    let renderWidth: Int
    let renderHeight: Int
    let palette: AcidScopePalette

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(String(format: "%.0f FPS", telemetry.metrics.renderFps))
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundStyle(palette.accent)
            Text("\(renderWidth)×\(renderHeight)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(palette.hudText.opacity(0.75))
        }
    }
}

private struct VisualizerRootView: View {
    @Bindable var controller: AcidScopeAppController
    let onDrawableSizeChanged: @MainActor @Sendable (CGSize, NSScreen?) -> Void
    let onDidPresentFrame: @Sendable () -> Void
    let onVisibilityChanged: @MainActor @Sendable (Bool) -> Void

    var body: some View {
        ZStack {
            MetalPreviewView(
                surfacePool: controller.surfacePool,
                scalingMode: controller.aspectScalingMode,
                targetFPS: controller.localVideo.fps,
                onDrawableSizeChanged: onDrawableSizeChanged,
                onDidPresentFrame: onDidPresentFrame,
                onVisibilityChanged: onVisibilityChanged
            )
            RetroHUDOverlayView(controller: controller)
        }
        .ignoresSafeArea()
    }
}

@MainActor
private final class VisualizerWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class VisualizerWindowController: NSWindowController, NSWindowDelegate {
    private let controller: AcidScopeAppController
    private var borderlessActive = false
    private var modalOverlaySuppressed = false
    private var pendingModeAfterExitFullScreen: (mode: LocalDisplayMode, displayId: String?)?
    private var pendingCloseAfterExitFullScreen = false
    private var savedWindowFrame: NSRect?
    private var savedStyleMask: NSWindow.StyleMask?
    private var savedLevel: NSWindow.Level?
    private var cursorHideTimer: Timer?
    private var isCursorHidden = false
    private var localKeyMonitor: Any?
    private var localMouseMonitor: Any?

    init(controller: AcidScopeAppController) {
        self.controller = controller

        let window = VisualizerWindow(
            contentRect: NSRect(x: 160, y: 120, width: 1280, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "AcidScope Visualizer"
        window.backgroundColor = .black
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.minSize = NSSize(width: 480, height: 270)
        window.acceptsMouseMovedEvents = true

        let renderCoordinator = controller.renderCoordinator
        let rootView = VisualizerRootView(
            controller: controller,
            onDrawableSizeChanged: { [weak controller] size, screen in
                guard let controller else { return }
                let isFullscreen = controller.localVideo.mode == .fullscreen || controller.localVideo.mode == .borderlessFullscreen
                controller.updateVisualizerViewport(drawableSize: size, screen: screen, immediate: isFullscreen)
            },
            onDidPresentFrame: {
                renderCoordinator?.notifyDisplayVSync()
            },
            onVisibilityChanged: { [weak controller] visible in
                controller?.setVisualizerVisible(visible)
            }
        )

        window.contentView = NSHostingView(rootView: rootView)
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func open() {
        pendingCloseAfterExitFullScreen = false
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        installEventMonitors()
        controller.setVisualizerDisplaySyncActive(true)
        controller.setVisualizerVisible(true)
        syncCurrentViewport(immediate: true)
    }

    func closeVisualizer() {
        pendingModeAfterExitFullScreen = nil
        exitBorderlessFullscreenIfNeeded()
        showCursorIfNeeded()
        removeEventMonitors()
        controller.setVisualizerDisplaySyncActive(false)
        controller.setVisualizerVisible(false)
        if let window, window.styleMask.contains(.fullScreen) {
            pendingCloseAfterExitFullScreen = true
            window.toggleFullScreen(nil)
        } else {
            pendingCloseAfterExitFullScreen = false
            window?.orderOut(nil)
        }
    }

    func apply(mode: LocalDisplayMode, displayId: String?) {
        guard let window else { return }
        if !window.isVisible {
            open()
        }

        switch mode {
        case .windowed:
            if window.styleMask.contains(.fullScreen) {
                pendingModeAfterExitFullScreen = (mode: .windowed, displayId: displayId)
                window.toggleFullScreen(nil)
                return
            }
            pendingModeAfterExitFullScreen = nil
            exitBorderlessFullscreenIfNeeded()
            if let target = controller.screen(for: displayId), window.screen != target {
                let frame = target.visibleFrame
                let w = min(1280.0, frame.width * 0.8)
                let h = min(720.0, frame.height * 0.8)
                window.setFrame(
                    NSRect(
                        x: frame.midX - w / 2,
                        y: frame.midY - h / 2,
                        width: w,
                        height: h
                    ),
                    display: true
                )
                syncCurrentViewport(immediate: true)
            }
            showCursorIfNeeded()

        case .fullscreen:
            pendingModeAfterExitFullScreen = nil
            exitBorderlessFullscreenIfNeeded()
            if let target = controller.screen(for: displayId), window.screen != target {
                if window.styleMask.contains(.fullScreen) {
                    pendingModeAfterExitFullScreen = (mode: .fullscreen, displayId: displayId)
                    window.toggleFullScreen(nil)
                    return
                }
                let frame = target.visibleFrame
                let w = min(window.frame.width, frame.width * 0.9)
                let h = min(window.frame.height, frame.height * 0.9)
                window.setFrame(
                    NSRect(
                        x: frame.midX - w / 2,
                        y: frame.midY - h / 2,
                        width: w,
                        height: h
                    ),
                    display: true
                )
            }
            if !window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
            scheduleCursorHide()

        case .borderlessFullscreen:
            if window.styleMask.contains(.fullScreen) {
                pendingModeAfterExitFullScreen = (mode: .borderlessFullscreen, displayId: displayId)
                window.toggleFullScreen(nil)
                return
            }
            pendingModeAfterExitFullScreen = nil
            enterBorderlessFullscreen(on: controller.screen(for: displayId))
        }
    }

    func windowWillClose(_ notification: Notification) {
        pendingModeAfterExitFullScreen = nil
        pendingCloseAfterExitFullScreen = false
        exitBorderlessFullscreenIfNeeded()
        showCursorIfNeeded()
        removeEventMonitors()
        controller.setVisualizerDisplaySyncActive(false)
        controller.setVisualizerOpen(false)
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        controller.recordLocalDisplayMode(.fullscreen)
        syncCurrentViewport(immediate: true)
        scheduleCursorHide()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        if pendingCloseAfterExitFullScreen {
            pendingCloseAfterExitFullScreen = false
            showCursorIfNeeded()
            window?.orderOut(nil)
            return
        }
        if let pending = pendingModeAfterExitFullScreen {
            pendingModeAfterExitFullScreen = nil
            apply(mode: pending.mode, displayId: pending.displayId)
            return
        }
        if !borderlessActive {
            controller.recordLocalDisplayMode(.windowed)
        }
        syncCurrentViewport(immediate: true)
        showCursorIfNeeded()
    }

    func windowDidFailToExitFullScreen(_ window: NSWindow, error: any Error) {
        pendingModeAfterExitFullScreen = nil
        if pendingCloseAfterExitFullScreen {
            pendingCloseAfterExitFullScreen = false
            window.orderOut(nil)
        }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        let visible = window.isVisible && window.occlusionState.contains(.visible)
        controller.setVisualizerDisplaySyncActive(visible)
        controller.setVisualizerVisible(visible)
    }

    func windowDidChangeScreen(_ notification: Notification) {
        syncCurrentViewport(immediate: true)
    }

    func windowDidChangeBackingProperties(_ notification: Notification) {
        syncCurrentViewport(immediate: true)
    }

    private func syncCurrentViewport(immediate: Bool) {
        guard let window else { return }
        let bounds = window.contentView?.bounds.size ?? window.contentLayoutRect.size
        let scale = window.backingScaleFactor
        let pixelSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        controller.updateVisualizerViewport(drawableSize: pixelSize, screen: window.screen, immediate: immediate)
    }

    // MARK: - Borderless Fullscreen

    func setModalOverlaySuppressed(_ suppressed: Bool) {
        guard modalOverlaySuppressed != suppressed else { return }
        modalOverlaySuppressed = suppressed
        guard borderlessActive, let window else { return }
        if suppressed {
            window.level = .normal
            showCursorIfNeeded()
        } else {
            window.level = .screenSaver
            scheduleCursorHide()
        }
    }

    private func enterBorderlessFullscreen(on screen: NSScreen?) {
        guard let window, let target = screen ?? window.screen ?? NSScreen.main else { return }
        if !borderlessActive {
            savedWindowFrame = window.frame
            savedStyleMask = window.styleMask
            savedLevel = window.level
        }
        borderlessActive = true
        window.styleMask = [.borderless]
        window.level = modalOverlaySuppressed ? .normal : .screenSaver
        window.setFrame(target.frame, display: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(window.contentView)
        syncCurrentViewport(immediate: true)
        if modalOverlaySuppressed {
            showCursorIfNeeded()
        } else {
            scheduleCursorHide()
        }
    }

    private func exitBorderlessFullscreenIfNeeded() {
        guard borderlessActive, let window else { return }
        borderlessActive = false
        window.level = savedLevel ?? .normal
        window.styleMask = savedStyleMask ?? [.titled, .closable, .miniaturizable, .resizable]
        window.title = "AcidScope Visualizer"
        if let savedWindowFrame {
            window.setFrame(savedWindowFrame, display: true)
        }
        syncCurrentViewport(immediate: true)
        showCursorIfNeeded()
    }

    // MARK: - Cursor Auto-Hide

    private func scheduleCursorHide() {
        cursorHideTimer?.invalidate()
        guard !modalOverlaySuppressed,
              borderlessActive || (window?.styleMask.contains(.fullScreen) == true) else { return }
        cursorHideTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      !self.modalOverlaySuppressed,
                      let window = self.window,
                      self.borderlessActive || window.styleMask.contains(.fullScreen),
                      NSMouseInRect(NSEvent.mouseLocation, window.frame, false) else {
                    return
                }
                if !self.isCursorHidden {
                    NSCursor.hide()
                    self.isCursorHidden = true
                }
            }
        }
    }

    private func showCursorIfNeeded() {
        cursorHideTimer?.invalidate()
        cursorHideTimer = nil
        if isCursorHidden {
            NSCursor.unhide()
            isCursorHidden = false
        }
    }

    // MARK: - Keyboard & Mouse Monitors

    private func installEventMonitors() {
        if localKeyMonitor == nil {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                if self.handleKeyDown(event) {
                    return nil
                }
                return event
            }
        }
        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown]) { [weak self] event in
                guard let self else { return event }
                if event.window === self.window {
                    self.showCursorIfNeeded()
                    if self.borderlessActive || (self.window?.styleMask.contains(.fullScreen) == true) {
                        self.scheduleCursorHide()
                    }
                } else if self.isCursorHidden {
                    self.showCursorIfNeeded()
                }
                return event
            }
        }
    }

    private func removeEventMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 49: // Space
            controller.toggleLock()
            return true
        case 124: // Right arrow
            controller.nextPreset(transition: event.modifierFlags.contains(.option) ? .hard : .soft)
            return true
        case 123: // Left arrow
            controller.previousPreset(transition: event.modifierFlags.contains(.option) ? .hard : .soft)
            return true
        case 53: // Esc
            if borderlessActive {
                exitBorderlessFullscreenIfNeeded()
                controller.recordLocalDisplayMode(.windowed)
                return true
            }
            if window?.styleMask.contains(.fullScreen) == true {
                window?.toggleFullScreen(nil)
                return true
            }
            return false
        default:
            break
        }

        guard let chars = event.charactersIgnoringModifiers?.lowercased() else { return false }
        switch chars {
        case "r":
            controller.randomPreset()
            return true
        case "f":
            if borderlessActive || window?.styleMask.contains(.fullScreen) == true {
                controller.setDisplayMode(.windowed, displayId: controller.localVideo.displayId)
            } else {
                controller.setDisplayMode(.borderlessFullscreen, displayId: controller.localVideo.displayId)
            }
            return true
        case "h":
            controller.cycleHUDMode()
            return true
        case "l":
            controller.toggleFavorite()
            return true
        case "m":
            controller.toggleMute()
            return true
        case "p":
            controller.togglePause()
            return true
        case "n":
            controller.toggleNDIVideo()
            return true
        default:
            return false
        }
    }
}
