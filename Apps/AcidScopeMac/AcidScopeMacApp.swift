import AcidScopeProtocol
import SwiftUI

@main
struct AcidScopeMacApp: App {
    var body: some Scene {
        WindowGroup {
            VStack(spacing: 12) {
                Text("AcidScope")
                    .font(.system(.title, design: .monospaced).bold())
                Text("Phase 0 Foundation Ready · API v\(AcidScopeBonjourConstants.apiVersion)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding()
            .frame(minWidth: 420, minHeight: 240)
        }
    }
}
