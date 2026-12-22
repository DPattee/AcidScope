import AcidScopeControl
import AcidScopeProtocol
import AppKit
import SwiftUI

@MainActor
final class AcidScopeAppDelegate: NSObject, NSApplicationDelegate {
    let controller = AcidScopeAppController()
    private var visualizerController: VisualizerWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let viz = VisualizerWindowController(controller: controller)
        self.visualizerController = viz

        controller.onToggleVisualizerWindow = { [weak self] open in
            guard let self else { return }
            if open {
                self.visualizerController?.open()
            } else {
                self.visualizerController?.closeVisualizer()
            }
        }
        controller.onApplyVisualizerMode = { [weak self] mode, displayId in
            self?.visualizerController?.apply(mode: mode, displayId: displayId)
        }

        controller.bootstrap()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        visualizerController?.closeVisualizer()
        controller.shutdown()
    }
}

@main
struct AcidScopeMacApp: App {
    @NSApplicationDelegateAdaptor(AcidScopeAppDelegate.self) private var appDelegate

    var body: some Scene {
        Window("AcidScope Controls", id: "controls") {
            ControlWindowView(controller: appDelegate.controller)
        }
        .defaultSize(width: 900, height: 620)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About AcidScope") {
                    let info = Bundle.main.infoDictionary
                    let build = info?["CFBundleVersion"] as? String ?? "0"
                    let sha = info?["GitCommitSHA"] as? String
                    let versionDetail: String
                    if let sha, !sha.isEmpty, sha != "unknown" {
                        versionDetail = "\(build) • \(sha)"
                    } else {
                        versionDetail = build
                    }
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.alignment = .center
                    let credits = NSAttributedString(
                        string: "NDI® is a registered trademark of Vizrt NDI AB.\nIncludes libprojectM (LGPL-2.1) and MIT-licensed starter presets.",
                        attributes: [
                            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                            .foregroundColor: NSColor.secondaryLabelColor,
                            .paragraphStyle: paragraph
                        ]
                    )
                    NSApplication.shared.orderFrontStandardAboutPanel(
                        options: [
                            .version: versionDetail,
                            .credits: credits
                        ]
                    )
                }
            }
        }

        MenuBarExtra {
            MenuBarMenuView(controller: appDelegate.controller)
        } label: {
            MenuBarStatusLabel(controller: appDelegate.controller)
        }
    }
}

@MainActor
private struct MenuBarStatusLabel: View {
    @Bindable var controller: AcidScopeAppController

    private var iconName: String {
        if controller.isNDIStreamingActive {
            return "dot.radiowaves.left.and.right"
        }
        if controller.ndiVideo.enabled {
            return "dot.radiowaves.right"
        }
        if controller.isVisualizerOpen {
            return "waveform.circle.fill"
        }
        return "waveform"
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: iconName)
            if controller.ndiVideo.enabled && controller.ndiVideo.receiverCount > 0 {
                Text("\(controller.ndiVideo.receiverCount)")
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
            }
        }
        .accessibilityLabel("AcidScope")
    }
}

@MainActor
private struct MenuBarMenuView: View {
    @Bindable var controller: AcidScopeAppController
    @Environment(\.openWindow) private var openWindow

    private var statusLine: String {
        let localOpen = controller.isVisualizerOpen
        let ndi = controller.ndiVideo
        if ndi.enabled {
            if ndi.pauseWhenNoReceivers && ndi.receiverCount == 0 {
                return localOpen ? "Local Display · NDI Standby (0 RX)" : "NDI Standby (0 RX)"
            }
            return localOpen
                ? "Local + NDI · \(ndi.receiverCount) RX"
                : "Headless NDI · \(ndi.receiverCount) RX"
        }
        if localOpen {
            return "Local Display"
        }
        if controller.isControlPreviewVisible {
            return "Control Preview"
        }
        return "Idle (0% GPU)"
    }

    var body: some View {
        Text(statusLine)
        Text(controller.currentPreset?.title ?? "No Preset")
        if let playlist = controller.activePlaylist {
            Text("Playlist: \(playlist.name)")
        }
        Text("Audio: \(controller.activeAudioSource.displayName)")
        if controller.ndiVideo.enabled {
            Text("NDI: \(controller.ndiVideo.width)×\(controller.ndiVideo.height) @ \(Int(controller.ndiVideo.fps.rounded())) · \(controller.ndiVideo.streamName)")
        }
        Divider()
        Button("Previous Preset") { controller.previousPreset() }
        Button("Next Preset") { controller.nextPreset() }
        Button("Random Preset") { controller.randomPreset() }
        Button(controller.playback.isPresetLocked ? "Unlock Preset" : "Lock Preset") {
            controller.toggleLock()
        }
        if !controller.playlists.isEmpty {
            Menu("Playlist") {
                Toggle(
                    "All Presets",
                    isOn: Binding(
                        get: { controller.activePlaylistId == nil },
                        set: { _ in controller.activatePlaylist(id: nil, loadIfNeeded: false) }
                    )
                )
                Divider()
                ForEach(controller.playlists) { playlist in
                    Toggle(
                        playlist.name,
                        isOn: Binding(
                            get: { controller.activePlaylistId == playlist.id },
                            set: { _ in controller.activatePlaylist(id: playlist.id) }
                        )
                    )
                }
            }
        }
        Divider()
        Menu("Audio Source") {
            let active = controller.activeAudioSource
            Toggle(
                "All System Audio",
                isOn: Binding(
                    get: { active.type == .systemTap },
                    set: { _ in controller.selectSystemAudioTap() }
                )
            )
            if !controller.runningAudioApps.isEmpty {
                Section("Running Apps") {
                    ForEach(controller.runningAudioApps) { app in
                        let key = app.bundleId ?? String(app.pid)
                        Toggle(
                            app.name,
                            isOn: Binding(
                                get: { active.type == .appTap && active.identifier == key },
                                set: { _ in controller.selectAppAudioTap(bundleIdOrPid: key, displayName: app.name) }
                            )
                        )
                    }
                }
            }
            if !controller.audioDevices.isEmpty {
                Section("Input Devices") {
                    ForEach(controller.audioDevices) { device in
                        Toggle(
                            device.name,
                            isOn: Binding(
                                get: { active.type == .inputDevice && active.identifier == device.uid },
                                set: { _ in controller.selectInputDevice(uid: device.uid) }
                            )
                        )
                    }
                }
            }
            if !controller.ndiSources.isEmpty {
                Section("NDI Sources") {
                    ForEach(controller.ndiSources) { src in
                        let isSelected = active.type == .ndi && active.identifier == src.name
                        let suffix = (isSelected && active.ndiConnectionState != nil)
                            ? " (\(active.ndiConnectionState!.rawValue.capitalized))"
                            : ""
                        Toggle(
                            "\(src.name)\(suffix)",
                            isOn: Binding(
                                get: { isSelected },
                                set: { _ in controller.selectNDIAudioSource(name: src.name, urlAddress: src.urlAddress) }
                            )
                        )
                    }
                }
            }
        }
        Button(controller.audioSettings.isMuted ? "Unmute Audio" : "Mute Audio") {
            controller.toggleMute()
        }
        Divider()
        Menu("Color Scheme") {
            ForEach(UIThemeMode.allCases) { mode in
                Toggle(
                    mode.label,
                    isOn: Binding(
                        get: { controller.themeMode == mode },
                        set: { _ in controller.themeMode = mode }
                    )
                )
            }
            Divider()
            Section("Appearance") {
                ForEach(UIAppearanceMode.allCases) { mode in
                    Toggle(
                        mode.label,
                        isOn: Binding(
                            get: { controller.appearanceMode == mode },
                            set: { _ in controller.appearanceMode = mode }
                        )
                    )
                }
            }
        }
        Divider()
        Button("Show Controls") {
            NSApplication.shared.activate(ignoringOtherApps: true)
            openWindow(id: "controls")
        }
        Button(controller.isVisualizerOpen ? "Hide Visualizer" : "Show Visualizer") {
            controller.setVisualizerOpen(!controller.isVisualizerOpen)
        }
        Toggle(
            "NDI Output: \(controller.ndiVideo.streamName)",
            isOn: Binding(
                get: { controller.ndiVideo.enabled },
                set: { controller.setNDIVideoEnabled($0) }
            )
        )
        Divider()
        Button("Quit AcidScope") {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
