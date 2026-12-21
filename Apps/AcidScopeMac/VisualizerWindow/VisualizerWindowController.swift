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
                            if controller.playback.isPresetLocked {
                                Text("[LOCK]")
                                    .foregroundStyle(palette.warning)
                            }
                            if controller.audioSettings.isMuted {
                                Text("[MUTE]")
                                    .foregroundStyle(palette.danger)
                            }
                        }
                        .font(.system(size: 12, design: .monospaced))
                    }
                    Spacer()
                    Text(String(format: "%.0f FPS", controller.metrics.renderFps))
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(palette.accent)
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

@MainActor
final class VisualizerWindowController: NSWindowController, NSWindowDelegate {
    private let controller: AcidScopeAppController
    private var borderlessActive = false
    private var savedWindowFrame: NSRect?
    private var savedStyleMask: NSWindow.StyleMask?
    private var savedLevel: NSWindow.Level?
    private var cursorHideTimer: Timer?
    private var isCursorHidden = false
    private var localKeyMonitor: Any?
    private var localMouseMonitor: Any?

    init(controller: AcidScopeAppController) {
        self.controller = controller

        let window = NSWindow(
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

        let rootView = ZStack {
            MetalPreviewView(
                surfacePool: controller.surfacePool,
                scalingMode: controller.aspectScalingMode,
                targetFPS: controller.localVideo.fps
            )
            RetroHUDOverlayView(controller: controller)
        }
        .ignoresSafeArea()

        window.contentView = NSHostingView(rootView: rootView)
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func open() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        installEventMonitors()
    }

    func closeVisualizer() {
        exitBorderlessFullscreenIfNeeded()
        showCursorIfNeeded()
        removeEventMonitors()
        window?.orderOut(nil)
    }

    func apply(mode: LocalDisplayMode, displayId: String?) {
        guard let window else { return }
        if !window.isVisible {
            open()
        }

        switch mode {
        case .windowed:
            if window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
            exitBorderlessFullscreenIfNeeded()
            if let target = controller.screen(for: displayId) {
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
            }
            showCursorIfNeeded()

        case .fullscreen:
            exitBorderlessFullscreenIfNeeded()
            if let target = controller.screen(for: displayId), window.screen != target {
                window.setFrameOrigin(target.frame.origin)
            }
            if !window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
            scheduleCursorHide()

        case .borderlessFullscreen:
            if window.styleMask.contains(.fullScreen) {
                window.toggleFullScreen(nil)
            }
            enterBorderlessFullscreen(on: controller.screen(for: displayId))
        }
    }

    func windowWillClose(_ notification: Notification) {
        exitBorderlessFullscreenIfNeeded()
        showCursorIfNeeded()
        removeEventMonitors()
        controller.isVisualizerOpen = false
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        scheduleCursorHide()
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        showCursorIfNeeded()
    }

    // MARK: - Borderless Fullscreen

    private func enterBorderlessFullscreen(on screen: NSScreen?) {
        guard let window, let target = screen ?? window.screen ?? NSScreen.main else { return }
        if !borderlessActive {
            savedWindowFrame = window.frame
            savedStyleMask = window.styleMask
            savedLevel = window.level
        }
        borderlessActive = true
        window.styleMask = [.borderless]
        window.level = .screenSaver
        window.setFrame(target.frame, display: true)
        window.makeKeyAndOrderFront(nil)
        scheduleCursorHide()
    }

    private func exitBorderlessFullscreenIfNeeded() {
        guard borderlessActive, let window else { return }
        borderlessActive = false
        window.level = savedLevel ?? .normal
        window.styleMask = savedStyleMask ?? [.titled, .closable, .miniaturizable, .resizable]
        if let savedWindowFrame {
            window.setFrame(savedWindowFrame, display: true)
        }
        showCursorIfNeeded()
    }

    // MARK: - Cursor Auto-Hide

    private func scheduleCursorHide() {
        cursorHideTimer?.invalidate()
        guard borderlessActive || (window?.styleMask.contains(.fullScreen) == true) else { return }
        cursorHideTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.borderlessActive || (self.window?.styleMask.contains(.fullScreen) == true) else { return }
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
                guard let self, event.window === self.window else { return event }
                self.showCursorIfNeeded()
                if self.borderlessActive || (self.window?.styleMask.contains(.fullScreen) == true) {
                    self.scheduleCursorHide()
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
                controller.localVideo = LocalVideoState(
                    enabled: true, mode: .windowed, displayId: controller.localVideo.displayId,
                    hudMode: controller.localVideo.hudMode, fps: controller.localVideo.fps
                )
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
                apply(mode: .windowed, displayId: controller.localVideo.displayId)
            } else {
                apply(mode: .borderlessFullscreen, displayId: controller.localVideo.displayId)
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
        default:
            return false
        }
    }
}
