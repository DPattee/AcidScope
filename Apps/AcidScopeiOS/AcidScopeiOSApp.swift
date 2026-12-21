import AcidScopeProtocol
import SwiftUI

@main
struct AcidScopeiOSApp: App {
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 12) {
                Text("AcidScope Remote")
                    .font(.system(.title, design: .monospaced).bold())
                Text("Phase 0 Foundation Ready · API v\(AcidScopeBonjourConstants.apiVersion)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
    }
}
