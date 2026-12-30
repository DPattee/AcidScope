import SwiftUI

@main
struct AcidScopeiOSApp: App {
    @State private var settings: RemoteSettingsStore
    @State private var hostStore: PairedHostStore
    @State private var browser: BonjourHostBrowser
    @State private var manager: RemoteConnectionManager

    init() {
        let settings = RemoteSettingsStore()
        let hostStore = PairedHostStore()
        let haptics = HapticsEngine(settings: settings)
        let browser = BonjourHostBrowser()
        let manager = RemoteConnectionManager(
            hostStore: hostStore,
            settings: settings,
            haptics: haptics
        )
        _settings = State(initialValue: settings)
        _hostStore = State(initialValue: hostStore)
        _browser = State(initialValue: browser)
        _manager = State(initialValue: manager)
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(
                manager: manager,
                hostStore: hostStore,
                browser: browser,
                settings: settings
            )
        }
    }
}
