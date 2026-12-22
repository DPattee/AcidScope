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

        MenuBarExtra("AcidScope", systemImage: appDelegate.controller.isVisualizerOpen ? "waveform.circle.fill" : "waveform") {
            Text(appDelegate.controller.currentPreset?.title ?? "No Preset")
            Text("Audio: \(appDelegate.controller.activeAudioSource.displayName)")
            Divider()
            Button("Previous Preset") { appDelegate.controller.previousPreset() }
            Button("Next Preset") { appDelegate.controller.nextPreset() }
            Button("Random Preset") { appDelegate.controller.randomPreset() }
            Button(appDelegate.controller.playback.isPresetLocked ? "Unlock Preset" : "Lock Preset") {
                appDelegate.controller.toggleLock()
            }
            Divider()
            Menu("Audio Source") {
                let active = appDelegate.controller.activeAudioSource
                Toggle(
                    "All System Audio",
                    isOn: Binding(
                        get: { active.type == .systemTap },
                        set: { _ in appDelegate.controller.selectSystemAudioTap() }
                    )
                )
                if !appDelegate.controller.runningAudioApps.isEmpty {
                    Section("Running Apps") {
                        ForEach(appDelegate.controller.runningAudioApps) { app in
                            let key = app.bundleId ?? String(app.pid)
                            Toggle(
                                app.name,
                                isOn: Binding(
                                    get: { active.type == .appTap && active.identifier == key },
                                    set: { _ in appDelegate.controller.selectAppAudioTap(bundleIdOrPid: key, displayName: app.name) }
                                )
                            )
                        }
                    }
                }
                if !appDelegate.controller.audioDevices.isEmpty {
                    Section("Input Devices") {
                        ForEach(appDelegate.controller.audioDevices) { device in
                            Toggle(
                                device.name,
                                isOn: Binding(
                                    get: { active.type == .inputDevice && active.identifier == device.uid },
                                    set: { _ in appDelegate.controller.selectInputDevice(uid: device.uid) }
                                )
                            )
                        }
                    }
                }
            }
            Button(appDelegate.controller.audioSettings.isMuted ? "Unmute Audio" : "Mute Audio") {
                appDelegate.controller.toggleMute()
            }
            Divider()
            Menu("Color Scheme") {
                ForEach(UIThemeMode.allCases) { mode in
                    Toggle(
                        mode.label,
                        isOn: Binding(
                            get: { appDelegate.controller.themeMode == mode },
                            set: { _ in appDelegate.controller.themeMode = mode }
                        )
                    )
                }
                Divider()
                Section("Appearance") {
                    ForEach(UIAppearanceMode.allCases) { mode in
                        Toggle(
                            mode.label,
                            isOn: Binding(
                                get: { appDelegate.controller.appearanceMode == mode },
                                set: { _ in appDelegate.controller.appearanceMode = mode }
                            )
                        )
                    }
                }
            }
            Divider()
            Button(appDelegate.controller.isVisualizerOpen ? "Hide Visualizer" : "Show Visualizer") {
                appDelegate.controller.setVisualizerOpen(!appDelegate.controller.isVisualizerOpen)
            }
            Divider()
            Button("Quit AcidScope") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }
}
