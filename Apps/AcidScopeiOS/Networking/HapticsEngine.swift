import UIKit

@MainActor
final class HapticsEngine {
    private let settings: RemoteSettingsStore
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let notification = UINotificationFeedbackGenerator()

    init(settings: RemoteSettingsStore) {
        self.settings = settings
    }

    func tap() {
        guard settings.hapticsEnabled else { return }
        lightImpact.impactOccurred()
    }

    func hardAction() {
        guard settings.hapticsEnabled else { return }
        mediumImpact.impactOccurred()
    }

    func success() {
        guard settings.hapticsEnabled else { return }
        notification.notificationOccurred(.success)
    }

    func error() {
        guard settings.hapticsEnabled else { return }
        notification.notificationOccurred(.error)
    }
}
