import AcidScopeProtocol
import Foundation

/// Injectable runtime dependencies for `AcidScopeCLICore` commands.
public struct CLIEnvironment: Sendable {
    public let configStore: CLIConfigStore
    public let processEnvironment: [String: String]
    public let apiClientFactory: @Sendable (URL, String?) -> AcidScopeAPIClient
    public let webSocketTransport: any AcidScopeWebSocketTransport
    public let discoverer: any AcidScopeDiscovering
    public let output: CLIOutputWriter
    public let inputReader: @Sendable (String) -> String?
    public let defaultClientName: @Sendable () -> String

    public init(
        configStore: CLIConfigStore = CLIConfigStore(),
        processEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        apiClientFactory: @escaping @Sendable (URL, String?) -> AcidScopeAPIClient = { url, token in
            AcidScopeAPIClient(baseURL: url, bearerToken: token)
        },
        webSocketTransport: any AcidScopeWebSocketTransport = CLIWebSocketTransportFactory.makeDefault(),
        discoverer: any AcidScopeDiscovering = AcidScopeDiscoveryFactory.makeDefault(),
        output: CLIOutputWriter = .standard,
        inputReader: @escaping @Sendable (String) -> String? = { prompt in
            CLIOutputWriter.standard.writeError(prompt)
            return Swift.readLine(strippingNewline: true)
        },
        defaultClientName: @escaping @Sendable () -> String = {
            let host = ProcessInfo.processInfo.hostName
            return host.isEmpty ? "acidscope CLI" : "\(host) CLI"
        }
    ) {
        self.configStore = configStore
        self.processEnvironment = processEnvironment
        self.apiClientFactory = apiClientFactory
        self.webSocketTransport = webSocketTransport
        self.discoverer = discoverer
        self.output = output
        self.inputReader = inputReader
        self.defaultClientName = defaultClientName
    }

    public static let live = CLIEnvironment()
}

/// Process-global current environment holder allowing deterministic injection inside tests.
public enum CLIRuntime {
    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var currentEnv: CLIEnvironment = .live

        func get() -> CLIEnvironment {
            lock.lock()
            let value = currentEnv
            lock.unlock()
            return value
        }

        func set(_ env: CLIEnvironment) {
            lock.lock()
            currentEnv = env
            lock.unlock()
        }
    }

    private static let box = Box()

    public static var current: CLIEnvironment {
        get { box.get() }
        set { box.set(newValue) }
    }
}
