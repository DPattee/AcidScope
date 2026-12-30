import AcidScopeProtocol
import Foundation

public enum CLIWebSocketTransportFactory: Sendable {
    public static func makeDefault() -> any AcidScopeWebSocketTransport {
        #if canImport(Darwin)
        return URLSessionAcidScopeWebSocketTransport()
        #else
        return NIOWebSocketTransport()
        #endif
    }
}
