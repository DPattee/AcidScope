import AcidScopeControl
import Foundation

/// Constructs the platform/distribution-appropriate software updater provider.
/// Profile A direct-distribution builds link Sparkle 2; Profile B (MAS) builds define
/// `ACIDSCOPE_MAS` and fall back to `NoOpSoftwareUpdaterProvider`.
@MainActor
enum SoftwareUpdaterFactory {
    static func makeDefault(
        onUpdateUIPresentationChanged: (@MainActor (Bool) -> Void)? = nil
    ) -> any SoftwareUpdaterProvider {
        #if canImport(Sparkle) && !ACIDSCOPE_MAS
        SparkleUpdaterProvider(onUpdateUIPresentationChanged: onUpdateUIPresentationChanged)
        #else
        NoOpSoftwareUpdaterProvider()
        #endif
    }
}

#if canImport(Sparkle) && !ACIDSCOPE_MAS
import AppKit
import OSLog
import Sparkle

private final class SparkleUpdaterDelegate: NSObject, SPUUpdaterDelegate {
    private let feedURLOverride: String?
    var onUpdateCycleFinished: (@MainActor () -> Void)?
    private static let logger = Logger(subsystem: "com.acidscope.mac", category: "updates")

    init(feedURLOverride: String?) {
        self.feedURLOverride = feedURLOverride
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        feedURLOverride
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        Self.logger.info("Sparkle is relaunching AcidScope to finish installing an update.")
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        onUpdateCycleFinished?()
    }
}

@MainActor
private final class SparkleUserDriverDelegate: NSObject, SPUStandardUserDriverDelegate {
    var onModalAlertVisibilityChanged: (@MainActor (Bool) -> Void)?
    var onUpdateSessionUIVisibilityChanged: (@MainActor (Bool) -> Void)?

    nonisolated func standardUserDriverWillShowModalAlert() {
        MainActor.assumeIsolated {
            onModalAlertVisibilityChanged?(true)
        }
    }

    nonisolated func standardUserDriverDidShowModalAlert() {
        MainActor.assumeIsolated {
            onModalAlertVisibilityChanged?(false)
        }
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard handleShowingUpdate else { return }
        MainActor.assumeIsolated {
            onUpdateSessionUIVisibilityChanged?(true)
        }
    }

    nonisolated func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated {
            onUpdateSessionUIVisibilityChanged?(false)
            onModalAlertVisibilityChanged?(false)
        }
    }
}

@MainActor
final class SparkleUpdaterProvider: SoftwareUpdaterProvider {
    private static let logger = Logger(subsystem: "com.acidscope.mac", category: "updates")

    private let configuration: SoftwareUpdateConfiguration
    private let updaterDelegate: SparkleUpdaterDelegate
    private let userDriverDelegate: SparkleUserDriverDelegate
    private let updaterController: SPUStandardUpdaterController
    private let onUpdateUIPresentationChanged: (@MainActor (Bool) -> Void)?
    private var observations: [NSKeyValueObservation] = []
    private var hasStarted = false
    private var startError: String?
    private var isModalAlertPresented = false
    private var isSessionUIPresented = false
    private var lastReportedPresentingUI = false

    var onStateChanged: (@MainActor (SoftwareUpdaterState) -> Void)?

    private(set) var state: SoftwareUpdaterState {
        didSet {
            guard state != oldValue else { return }
            onStateChanged?(state)
        }
    }

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        onUpdateUIPresentationChanged: (@MainActor (Bool) -> Void)? = nil
    ) {
        self.onUpdateUIPresentationChanged = onUpdateUIPresentationChanged

        let envOverride = environment["ACIDSCOPE_SPARKLE_FEED_URL"]
        let config = SoftwareUpdateConfiguration.from(
            infoDictionary: Bundle.main.infoDictionary,
            feedURLOverride: envOverride
        )
        self.configuration = config

        let trimmedOverride = envOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validatedOverride: String? = (trimmedOverride?.isEmpty == false && config.isValid)
            ? config.feedURL?.absoluteString
            : nil

        let delegate = SparkleUpdaterDelegate(feedURLOverride: validatedOverride)
        let driverDelegate = SparkleUserDriverDelegate()
        self.updaterDelegate = delegate
        self.userDriverDelegate = driverDelegate
        self.updaterController = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: delegate,
            userDriverDelegate: driverDelegate
        )
        self.state = SoftwareUpdaterState(
            isAvailable: true,
            isConfigured: false,
            canCheckForUpdates: false,
            automaticallyChecksForUpdates: config.automaticChecksDefault,
            automaticallyDownloadsUpdates: false,
            lastUpdateCheckDate: nil,
            feedURLString: config.feedURLString,
            statusError: config.validationError
        )

        delegate.onUpdateCycleFinished = { [weak self] in
            self?.clearUpdateUIPresentation()
        }
        driverDelegate.onModalAlertVisibilityChanged = { [weak self] presented in
            self?.setModalAlertPresented(presented)
        }
        driverDelegate.onUpdateSessionUIVisibilityChanged = { [weak self] presented in
            self?.setSessionUIPresented(presented)
        }
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        guard configuration.isValid else {
            let message = configuration.validationError ?? "Software updates are not configured."
            Self.logger.warning("Sparkle updater disabled: \(message, privacy: .public)")
            state = SoftwareUpdaterState(
                isAvailable: true,
                isConfigured: false,
                canCheckForUpdates: false,
                automaticallyChecksForUpdates: false,
                automaticallyDownloadsUpdates: false,
                lastUpdateCheckDate: nil,
                feedURLString: configuration.feedURLString,
                statusError: message
            )
            return
        }

        let updater = updaterController.updater
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.refreshState()
                }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.refreshState()
                }
            },
            updater.observe(\.automaticallyDownloadsUpdates, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.refreshState()
                }
            },
            updater.observe(\.lastUpdateCheckDate, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.refreshState()
                }
            }
        ]

        do {
            try updater.start()
            startError = nil
        } catch {
            observations.removeAll()
            startError = error.localizedDescription
            Self.logger.error("Failed to start Sparkle updater: \(error.localizedDescription, privacy: .public)")
        }

        refreshState()
    }

    func checkForUpdates() {
        guard state.isConfigured, updaterController.updater.canCheckForUpdates else { return }
        setSessionUIPresented(true)
        NSApplication.shared.activate(ignoringOtherApps: true)
        updaterController.checkForUpdates(nil)
    }

    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        guard state.isConfigured else { return }
        updaterController.updater.automaticallyChecksForUpdates = enabled
        refreshState()
    }

    func setAutomaticallyDownloadsUpdates(_ enabled: Bool) {
        guard state.isConfigured else { return }
        updaterController.updater.automaticallyDownloadsUpdates = enabled
        refreshState()
    }

    private func setModalAlertPresented(_ presented: Bool) {
        isModalAlertPresented = presented
        syncUpdateUIPresentation()
    }

    private func setSessionUIPresented(_ presented: Bool) {
        isSessionUIPresented = presented
        syncUpdateUIPresentation()
    }

    private func clearUpdateUIPresentation() {
        isModalAlertPresented = false
        isSessionUIPresented = false
        syncUpdateUIPresentation()
    }

    private func syncUpdateUIPresentation() {
        let presenting = isModalAlertPresented || isSessionUIPresented
        guard presenting != lastReportedPresentingUI else { return }
        lastReportedPresentingUI = presenting
        onUpdateUIPresentationChanged?(presenting)
    }

    private func refreshState() {
        let updater = updaterController.updater
        let configured = configuration.isValid && startError == nil
        let updated = SoftwareUpdaterState(
            isAvailable: true,
            isConfigured: configured,
            canCheckForUpdates: configured && updater.canCheckForUpdates,
            automaticallyChecksForUpdates: updater.automaticallyChecksForUpdates,
            automaticallyDownloadsUpdates: updater.automaticallyDownloadsUpdates,
            lastUpdateCheckDate: updater.lastUpdateCheckDate,
            feedURLString: configuration.feedURL?.absoluteString ?? configuration.feedURLString,
            statusError: startError ?? configuration.validationError
        )
        state = updated
    }
}
#endif
