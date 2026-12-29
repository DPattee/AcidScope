import AcidScopeProtocol
import Darwin
import dnssd
import Foundation
import Synchronization

public enum BonjourAdvertiserError: Error, LocalizedError, Sendable {
    case invalidPort
    case registerFailed(Int32)
    case setDispatchQueueFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidPort:
            return "Cannot advertise Bonjour service on port 0."
        case .registerFailed(let code):
            return "DNSServiceRegister failed with error code \(code)."
        case .setDispatchQueueFailed(let code):
            return "DNSServiceSetDispatchQueue failed with error code \(code)."
        }
    }
}

/// Advertises AcidScope's control API over Bonjour/mDNS (`_acidscope._tcp`) using native `dnssd`
/// so it attaches cleanly alongside Hummingbird's SwiftNIO TCP listener without RunLoop dependencies.
/// Uses `DispatchSpecificKey` reentrancy protection so callbacks cannot deadlock on `start()`/`stop()`.
public final class BonjourAdvertiser: @unchecked Sendable {
    private struct State: Sendable {
        var isAdvertising: Bool = false
        var registeredName: String?
        var lastError: String?
    }

    private let queue = DispatchQueue(label: "com.acidscope.bonjour")
    private let queueKey = DispatchSpecificKey<Void>()
    private let stateBox = Mutex<State>(State())
    private let callbackBox = Mutex<(@Sendable (Bool, String?, String?) -> Void)?>(nil)
    private var serviceRef: DNSServiceRef?

    public var onStateChanged: (@Sendable (Bool, String?, String?) -> Void)? {
        get { callbackBox.withLock { $0 } }
        set { callbackBox.withLock { $0 = newValue } }
    }

    public var isAdvertising: Bool {
        stateBox.withLock { $0.isAdvertising }
    }

    public var registeredName: String? {
        stateBox.withLock { $0.registeredName }
    }

    public init() {
        queue.setSpecific(key: queueKey, value: ())
    }

    deinit {
        stop()
    }

    private func performOnQueueSync(_ block: () -> Void) {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            block()
        } else {
            queue.sync(execute: block)
        }
    }

    public func start(name: String, port: UInt16, serverId: String) throws {
        guard port > 0 else {
            throw BonjourAdvertiserError.invalidPort
        }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let serviceName = trimmedName.isEmpty ? "AcidScope" : trimmedName
        let txtEntries = AcidScopeBonjourConstants.makeTXTRecord(serverId: serverId)

        var startError: BonjourAdvertiserError?
        performOnQueueSync {
            self.stopOnQueue()

            var txtRecord = TXTRecordRef()
            TXTRecordCreate(&txtRecord, 0, nil)
            defer { TXTRecordDeallocate(&txtRecord) }

            for (key, value) in txtEntries.sorted(by: { $0.key < $1.key }) {
                let bytes = Array(value.utf8)
                bytes.withUnsafeBufferPointer { buffer in
                    _ = TXTRecordSetValue(&txtRecord, key, UInt8(buffer.count), buffer.baseAddress)
                }
            }

            var ref: DNSServiceRef?
            let context = Unmanaged.passUnretained(self).toOpaque()
            let err = DNSServiceRegister(
                &ref,
                0,
                0, // All interfaces
                serviceName,
                AcidScopeBonjourConstants.serviceType,
                nil, // Default domain (local.)
                nil, // Default host
                port.bigEndian, // Network byte order required by dnssd
                TXTRecordGetLength(&txtRecord),
                TXTRecordGetBytesPtr(&txtRecord),
                Self.registerCallback,
                context
            )

            guard err == kDNSServiceErr_NoError, let ref else {
                startError = .registerFailed(err)
                self.updateState(isAdvertising: false, registeredName: nil, error: BonjourAdvertiserError.registerFailed(err).localizedDescription)
                return
            }

            let queueErr = DNSServiceSetDispatchQueue(ref, self.queue)
            guard queueErr == kDNSServiceErr_NoError else {
                DNSServiceRefDeallocate(ref)
                startError = .setDispatchQueueFailed(queueErr)
                self.updateState(isAdvertising: false, registeredName: nil, error: BonjourAdvertiserError.setDispatchQueueFailed(queueErr).localizedDescription)
                return
            }

            self.serviceRef = ref
            self.updateState(isAdvertising: true, registeredName: serviceName, error: nil)
        }

        if let startError {
            throw startError
        }
    }

    public func stop() {
        performOnQueueSync {
            self.stopOnQueue()
        }
    }

    private func stopOnQueue() {
        if let ref = serviceRef {
            DNSServiceRefDeallocate(ref)
            serviceRef = nil
        }
        let wasAdvertising = stateBox.withLock { $0.isAdvertising }
        if wasAdvertising {
            updateState(isAdvertising: false, registeredName: nil, error: nil)
        }
    }

    private func updateState(isAdvertising: Bool, registeredName: String?, error: String?) {
        stateBox.withLock { state in
            state.isAdvertising = isAdvertising
            state.registeredName = registeredName
            state.lastError = error
        }
        let cb = callbackBox.withLock { $0 }
        cb?(isAdvertising, registeredName, error)
    }

    private static let registerCallback: DNSServiceRegisterReply = { _, _, errorCode, namePtr, _, _, context in
        guard let context else { return }
        let advertiser = Unmanaged<BonjourAdvertiser>.fromOpaque(context).takeUnretainedValue()
        if errorCode == kDNSServiceErr_NoError {
            let resolved = namePtr.map { String(cString: $0) }
            advertiser.updateState(isAdvertising: true, registeredName: resolved, error: nil)
        } else {
            advertiser.updateState(
                isAdvertising: false,
                registeredName: nil,
                error: "Bonjour registration error \(errorCode)"
            )
        }
    }
}

/// Resolves the best active LAN IPv4 address for QR pairing URLs and display in the Remote Control panel.
public enum LocalNetworkAddressResolver: Sendable {
    public static func primaryLANIPv4() -> String {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let firstAddr = ifaddrPointer else {
            return "127.0.0.1"
        }
        defer { freeifaddrs(ifaddrPointer) }

        var preferredEn0: String?
        var otherEthernet: String?
        var fallback: String?

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            defer { ptr = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            guard isUp, isRunning, !isLoopback,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                addr,
                socklen_t(addr.pointee.sa_len),
                &hostname,
                socklen_t(hostname.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { continue }
            let ip = String(decoding: hostname.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard !ip.hasPrefix("169.254."), !ip.hasPrefix("127.") else { continue }

            let ifaceName = String(cString: current.pointee.ifa_name)
            if ifaceName == "en0" {
                preferredEn0 = ip
            } else if ifaceName.hasPrefix("en"), otherEthernet == nil {
                otherEthernet = ip
            } else if fallback == nil {
                fallback = ip
            }
        }

        return preferredEn0 ?? otherEthernet ?? fallback ?? "127.0.0.1"
    }
}
