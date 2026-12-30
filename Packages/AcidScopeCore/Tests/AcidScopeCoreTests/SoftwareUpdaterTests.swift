import Foundation
import Testing
@testable import AcidScopeControl

@MainActor
private final class MockSoftwareUpdaterProvider: SoftwareUpdaterProvider {
    var onStateChanged: (@MainActor (SoftwareUpdaterState) -> Void)?

    private(set) var startCount = 0
    private(set) var checkForUpdatesCount = 0
    private(set) var lastAutomaticChecksValue: Bool?
    private(set) var lastAutomaticDownloadsValue: Bool?

    var state: SoftwareUpdaterState {
        didSet {
            guard state != oldValue else { return }
            onStateChanged?(state)
        }
    }

    init(state: SoftwareUpdaterState) {
        self.state = state
    }

    func start() {
        startCount += 1
    }

    func checkForUpdates() {
        checkForUpdatesCount += 1
    }

    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        lastAutomaticChecksValue = enabled
        state.automaticallyChecksForUpdates = enabled
    }

    func setAutomaticallyDownloadsUpdates(_ enabled: Bool) {
        lastAutomaticDownloadsValue = enabled
        state.automaticallyDownloadsUpdates = enabled
    }

    func emit(_ newState: SoftwareUpdaterState) {
        state = newState
    }
}

struct SoftwareUpdateConfigurationTests {
    private static let validPublicKey = Data(repeating: 0x42, count: 32).base64EncodedString()
    private static let validHTTPSFeed = "https://github.com/DPattee/AcidScope/releases/latest/download/appcast.xml"

    @Test func validHTTPSFeedAndKeyPassesValidation() {
        let config = SoftwareUpdateConfiguration.from(infoDictionary: [
            "SUFeedURL": Self.validHTTPSFeed,
            "SUPublicEDKey": Self.validPublicKey,
            "SUEnableAutomaticChecks": false
        ])

        #expect(config.isValid)
        #expect(config.validationError == nil)
        #expect(config.feedURL?.absoluteString == Self.validHTTPSFeed)
        #expect(config.publicEDKey == Self.validPublicKey)
        #expect(config.automaticChecksDefault == false)
    }

    @Test func missingAutomaticChecksDefaultsToTrue() {
        let config = SoftwareUpdateConfiguration.from(infoDictionary: [
            "SUFeedURL": Self.validHTTPSFeed,
            "SUPublicEDKey": Self.validPublicKey
        ])

        #expect(config.isValid)
        #expect(config.automaticChecksDefault == true)
    }

    @Test func missingOrInvalidPublicKeyFailsValidation() {
        let missing = SoftwareUpdateConfiguration.from(infoDictionary: [
            "SUFeedURL": Self.validHTTPSFeed
        ])
        #expect(!missing.isValid)
        #expect(missing.validationError?.contains("SUPublicEDKey") == true)

        let empty = SoftwareUpdateConfiguration.from(infoDictionary: [
            "SUFeedURL": Self.validHTTPSFeed,
            "SUPublicEDKey": "   "
        ])
        #expect(!empty.isValid)
        #expect(empty.validationError?.contains("SUPublicEDKey") == true)

        let notBase64 = SoftwareUpdateConfiguration.from(infoDictionary: [
            "SUFeedURL": Self.validHTTPSFeed,
            "SUPublicEDKey": "not!valid!base64"
        ])
        #expect(!notBase64.isValid)
        #expect(notBase64.validationError?.contains("32-byte") == true)

        let wrongLength = SoftwareUpdateConfiguration.from(infoDictionary: [
            "SUFeedURL": Self.validHTTPSFeed,
            "SUPublicEDKey": Data(repeating: 0x01, count: 16).base64EncodedString()
        ])
        #expect(!wrongLength.isValid)
        #expect(wrongLength.validationError?.contains("32-byte") == true)
    }

    @Test func missingOrInsecureFeedURLFailsValidation() {
        let missing = SoftwareUpdateConfiguration.from(infoDictionary: [
            "SUPublicEDKey": Self.validPublicKey
        ])
        #expect(!missing.isValid)
        #expect(missing.validationError?.contains("SUFeedURL") == true)

        let insecure = SoftwareUpdateConfiguration.from(infoDictionary: [
            "SUFeedURL": "http://example.com/appcast.xml",
            "SUPublicEDKey": Self.validPublicKey
        ])
        #expect(!insecure.isValid)
        #expect(insecure.validationError?.contains("HTTPS") == true)

        let malformed = SoftwareUpdateConfiguration.from(infoDictionary: [
            "SUFeedURL": "not a url",
            "SUPublicEDKey": Self.validPublicKey
        ])
        #expect(!malformed.isValid)
        #expect(malformed.validationError != nil)

        let unencodedSpaces = SoftwareUpdateConfiguration.from(infoDictionary: [
            "SUFeedURL": "https://example.com/appcast with spaces.xml",
            "SUPublicEDKey": Self.validPublicKey
        ])
        #expect(!unencodedSpaces.isValid)
        #expect(unencodedSpaces.validationError?.contains("malformed") == true)
    }

    @Test func loopbackHTTPFeedOverrideIsAllowedAndInsecureOverrideIsRejected() {
        let ipv4 = SoftwareUpdateConfiguration.from(
            infoDictionary: [
                "SUFeedURL": Self.validHTTPSFeed,
                "SUPublicEDKey": Self.validPublicKey
            ],
            feedURLOverride: "http://127.0.0.1:8787/appcast.xml"
        )
        #expect(ipv4.isValid)
        #expect(ipv4.feedURL?.absoluteString == "http://127.0.0.1:8787/appcast.xml")

        let localhost = SoftwareUpdateConfiguration.from(
            infoDictionary: [
                "SUFeedURL": Self.validHTTPSFeed,
                "SUPublicEDKey": Self.validPublicKey
            ],
            feedURLOverride: "http://localhost:8787/appcast.xml"
        )
        #expect(localhost.isValid)
        #expect(localhost.feedURL?.absoluteString == "http://localhost:8787/appcast.xml")

        let rejected = SoftwareUpdateConfiguration.from(
            infoDictionary: [
                "SUFeedURL": Self.validHTTPSFeed,
                "SUPublicEDKey": Self.validPublicKey
            ],
            feedURLOverride: "http://remote.example.com/appcast.xml"
        )
        #expect(!rejected.isValid)
        #expect(rejected.validationError?.contains("HTTPS") == true)
    }
}

@MainActor
struct SoftwareUpdaterControllerTests {
    private func makeDefaults() -> (UserDefaults, String) {
        let suiteName = "com.acidscope.tests.softwareupdater.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (defaults, suiteName)
    }

    private func makeAvailableState(
        canCheck: Bool = true,
        autoCheck: Bool = true,
        autoDownload: Bool = false,
        lastCheck: Date? = nil,
        error: String? = nil
    ) -> SoftwareUpdaterState {
        SoftwareUpdaterState(
            isAvailable: true,
            isConfigured: true,
            canCheckForUpdates: canCheck,
            automaticallyChecksForUpdates: autoCheck,
            automaticallyDownloadsUpdates: autoDownload,
            lastUpdateCheckDate: lastCheck,
            feedURLString: "https://github.com/DPattee/AcidScope/releases/latest/download/appcast.xml",
            statusError: error
        )
    }

    @Test func defaultNoOpProviderIsUnavailableAndSafe() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = AcidScopeAppController(
            userDefaults: defaults,
            autoStartControlServer: false
        )
        defer { controller.shutdown() }

        #expect(!controller.isSoftwareUpdaterAvailable)
        #expect(!controller.canCheckForUpdates)
        #expect(!controller.automaticallyChecksForUpdates)
        #expect(!controller.automaticallyDownloadsUpdates)
        #expect(controller.lastUpdateCheckDate == nil)
        #expect(controller.softwareUpdaterError == nil)

        controller.checkForUpdates()
        controller.setAutomaticallyChecksForUpdates(true)
        controller.setAutomaticallyDownloadsUpdates(true)
        #expect(!controller.isSoftwareUpdaterAvailable)
    }

    @Test func availableProviderStartsChecksAndUpdatesPreferences() {
        let (defaults, suiteName) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let mock = MockSoftwareUpdaterProvider(state: makeAvailableState(canCheck: false, autoCheck: true, autoDownload: false))
        let controller = AcidScopeAppController(
            userDefaults: defaults,
            autoStartControlServer: false,
            softwareUpdaterProvider: mock
        )

        #expect(controller.isSoftwareUpdaterAvailable)
        #expect(!controller.canCheckForUpdates)

        controller.checkForUpdates()
        #expect(mock.checkForUpdatesCount == 0)

        controller.bootstrap()
        #expect(mock.startCount == 1)

        let checkedAt = Date(timeIntervalSince1970: 1_766_500_000)
        mock.emit(makeAvailableState(canCheck: true, autoCheck: true, autoDownload: false, lastCheck: checkedAt))
        #expect(controller.canCheckForUpdates)
        #expect(controller.lastUpdateCheckDate == checkedAt)

        controller.checkForUpdates()
        #expect(mock.checkForUpdatesCount == 1)

        controller.setAutomaticallyDownloadsUpdates(true)
        #expect(mock.lastAutomaticDownloadsValue == true)
        #expect(controller.automaticallyDownloadsUpdates)

        controller.setAutomaticallyChecksForUpdates(false)
        #expect(mock.lastAutomaticChecksValue == false)
        #expect(!controller.automaticallyChecksForUpdates)

        // Enabling automatic downloads while automatic checks are disabled is ignored
        controller.setAutomaticallyDownloadsUpdates(false)
        #expect(mock.lastAutomaticDownloadsValue == false)
        #expect(!controller.automaticallyDownloadsUpdates)

        controller.setAutomaticallyDownloadsUpdates(true)
        #expect(mock.lastAutomaticDownloadsValue == false)
        #expect(!controller.automaticallyDownloadsUpdates)

        // Unconfigured updater ignores preference mutations
        mock.emit(SoftwareUpdaterState(
            isAvailable: true,
            isConfigured: false,
            canCheckForUpdates: false,
            automaticallyChecksForUpdates: false,
            automaticallyDownloadsUpdates: false,
            lastUpdateCheckDate: nil,
            feedURLString: nil,
            statusError: "Not configured"
        ))
        controller.setAutomaticallyChecksForUpdates(true)
        #expect(mock.lastAutomaticChecksValue == false)
        #expect(!controller.automaticallyChecksForUpdates)

        controller.shutdown()
        mock.emit(makeAvailableState(canCheck: false, autoCheck: true, autoDownload: false, error: "After shutdown"))
        #expect(!controller.canCheckForUpdates)
        #expect(controller.softwareUpdaterError == "Not configured")
    }
}
