import AcidScopeProtocol
import SwiftUI

struct RootTabView: View {
    let manager: RemoteConnectionManager
    let hostStore: PairedHostStore
    let browser: BonjourHostBrowser
    let settings: RemoteSettingsStore

    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab: Tab = .remote
    @State private var pairingTarget: PairingInitialTarget?
    @State private var isShowingQRScanner: Bool = false

    enum Tab: Hashable {
        case remote
        case presets
        case outputs
        case hosts
    }

    private var palette: AcidScopeiOSPalette {
        AcidScopeiOSTheme.palette(
            for: settings.themeMode,
            appearance: settings.appearanceMode,
            system: systemColorScheme
        )
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            RemoteDeckView(
                manager: manager,
                hostStore: hostStore,
                settings: settings,
                onOpenHostsTab: { selectedTab = .hosts },
                onRequestPairing: { target in pairingTarget = target },
                onRequestQRScanner: { isShowingQRScanner = true }
            )
            .tabItem {
                Label("Remote", systemImage: "dial.medium.fill")
            }
            .tag(Tab.remote)

            PresetLibraryView(
                manager: manager,
                settings: settings
            )
            .tabItem {
                Label("Presets", systemImage: "sparkles")
            }
            .tag(Tab.presets)

            OutputsControlsView(
                manager: manager,
                settings: settings
            )
            .tabItem {
                Label("Outputs", systemImage: "display")
            }
            .tag(Tab.outputs)

            HostPickerView(
                manager: manager,
                hostStore: hostStore,
                browser: browser,
                settings: settings,
                onRequestPairing: { target in pairingTarget = target },
                onRequestQRScanner: { isShowingQRScanner = true }
            )
            .tabItem {
                Label("Hosts", systemImage: "bonjour")
            }
            .tag(Tab.hosts)
        }
        .tint(palette.accent)
        .preferredColorScheme(settings.appearanceMode.preferredColorScheme)
        .sheet(item: $pairingTarget) { target in
            PairingSheetView(
                target: target,
                manager: manager,
                settings: settings,
                onPaired: { _ in
                    selectedTab = .remote
                }
            )
        }
        .sheet(isPresented: $isShowingQRScanner) {
            QRCodeScannerSheet { payload in
                pairingTarget = .qrPayload(payload)
            }
        }
        .onAppear {
            browser.onResolvedHost = { discovered in
                manager.handleEndpointResolved(discovered)
            }
            browser.start()
            manager.setSceneActive(true)
            manager.connectToActiveHost()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                browser.start()
                manager.setSceneActive(true)
            case .background:
                browser.stop()
                manager.setSceneActive(false)
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .onOpenURL { url in
            if let payload = AcidScopePairingURL.parse(url) {
                pairingTarget = .qrPayload(payload)
            }
        }
    }
}
