import AcidScopeProtocol
import CryptoKit
import Foundation
import Security

/// Active 6-digit PIN pairing window displayed in the macOS Remote Control UI.
public struct PairingSession: Equatable, Sendable {
    public let pin: String
    public let createdAt: Date
    public let expiresAt: Date
    public let failedAttempts: Int
    public let maxFailedAttempts: Int

    public init(
        pin: String,
        createdAt: Date,
        expiresAt: Date,
        failedAttempts: Int = 0,
        maxFailedAttempts: Int = 5
    ) {
        self.pin = pin
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.failedAttempts = failedAttempts
        self.maxFailedAttempts = maxFailedAttempts
    }

    public var remainingAttempts: Int {
        max(0, maxFailedAttempts - failedAttempts)
    }

    public func isExpired(at now: Date = Date()) -> Bool {
        now >= expiresAt
    }
}

/// Manages 6-digit PIN pairing sessions (with automatic TTL expiry notifications),
/// SHA-256 hashed Bearer tokens, revocation, localhost auto-auth token validation,
/// and paired-client disk persistence (`0600`).
public actor AuthManager: ControlAuthProvider {
    private struct StoredClient: Codable, Sendable {
        let clientId: String
        let clientName: String
        let clientType: ClientType
        let tokenHashHex: String
        let createdAt: Date
        var lastSeenAt: Date

        var info: ClientInfo {
            ClientInfo(
                clientId: clientId,
                clientName: clientName,
                clientType: clientType,
                createdAt: createdAt,
                lastSeenAt: lastSeenAt
            )
        }
    }

    private struct StoredClientsFile: Codable, Sendable {
        let version: Int
        let clients: [StoredClient]
    }

    public nonisolated var authRequired: Bool { true }
    public nonisolated let storageURL: URL
    public nonisolated let pairingTTL: TimeInterval
    public nonisolated let maxFailedAttempts: Int

    private var serverId: String
    private var serverName: String
    private var localTokenHashHex: String?
    private var clients: [StoredClient] = []
    private var activeSession: PairingSession?
    private var expiryTask: Task<Void, Never>?
    private var lastSavedLastSeenAt: [String: Date] = [:]

    private let encoder = AcidScopeJSONCodec.makeEncoder()
    private let decoder = AcidScopeJSONCodec.makeDecoder()

    public var onClientsChanged: (@Sendable ([ClientInfo]) -> Void)?
    public var onPairingSessionChanged: (@Sendable (PairingSession?) -> Void)?
    public var onClientRevoked: (@Sendable (String) -> Void)?

    public init(
        serverId: String,
        serverName: String,
        storageURL: URL? = nil,
        pairingTTL: TimeInterval = 120.0,
        maxFailedAttempts: Int = 5
    ) {
        self.serverId = serverId
        self.serverName = serverName
        self.pairingTTL = max(0.05, pairingTTL)
        self.maxFailedAttempts = max(1, maxFailedAttempts)
        if let storageURL {
            self.storageURL = storageURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.storageURL = appSupport
                .appendingPathComponent("AcidScope", isDirectory: true)
                .appendingPathComponent("paired-clients.json", isDirectory: false)
        }

        self.clients = Self.loadClients(from: self.storageURL, decoder: decoder)
        for client in self.clients {
            self.lastSavedLastSeenAt[client.clientId] = client.lastSeenAt
        }
    }

    deinit {
        expiryTask?.cancel()
    }

    public func setCallbacks(
        onClientsChanged: (@Sendable ([ClientInfo]) -> Void)?,
        onPairingSessionChanged: (@Sendable (PairingSession?) -> Void)?,
        onClientRevoked: (@Sendable (String) -> Void)?
    ) {
        self.onClientsChanged = onClientsChanged
        self.onPairingSessionChanged = onPairingSessionChanged
        self.onClientRevoked = onClientRevoked
    }

    public func updateServerIdentity(serverId: String? = nil, serverName: String? = nil) {
        if let serverId { self.serverId = serverId }
        if let serverName { self.serverName = serverName }
    }

    public func setLocalToken(_ token: String?) {
        guard let token, !token.isEmpty else {
            localTokenHashHex = nil
            return
        }
        localTokenHashHex = Self.sha256Hex(token)
    }

    // MARK: - Pairing

    /// Starts a new single-use 6-digit PIN pairing session.
    /// When `now` is `nil` (real wall-clock session), automatically schedules a TTL expiry task
    /// that clears `activeSession` and invokes `onPairingSessionChanged(nil)` once elapsed.
    @discardableResult
    public func startPairingSession(now: Date? = nil, scheduleAutoExpiry: Bool? = nil) -> PairingSession {
        expiryTask?.cancel()
        expiryTask = nil

        let startTime = now ?? Date()
        let pin = Self.generateSixDigitPIN()
        let session = PairingSession(
            pin: pin,
            createdAt: startTime,
            expiresAt: startTime.addingTimeInterval(pairingTTL),
            failedAttempts: 0,
            maxFailedAttempts: maxFailedAttempts
        )
        activeSession = session
        onPairingSessionChanged?(session)

        let shouldSchedule = scheduleAutoExpiry ?? (now == nil)
        if shouldSchedule {
            let ttl = pairingTTL
            expiryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(ttl))
                guard !Task.isCancelled, let self else { return }
                await self.expireSessionIfMatching(pin: pin, createdAt: startTime)
            }
        }

        return session
    }

    private func expireSessionIfMatching(pin: String, createdAt: Date) {
        expiryTask = nil
        guard let session = activeSession,
              session.pin == pin,
              session.createdAt == createdAt else {
            return
        }
        activeSession = nil
        onPairingSessionChanged?(nil)
    }

    public func cancelPairingSession() {
        expiryTask?.cancel()
        expiryTask = nil
        guard activeSession != nil else { return }
        activeSession = nil
        onPairingSessionChanged?(nil)
    }

    public func currentPairingSession(now: Date = Date()) -> PairingSession? {
        guard let session = activeSession else { return nil }
        if session.isExpired(at: now) {
            expiryTask?.cancel()
            expiryTask = nil
            activeSession = nil
            onPairingSessionChanged?(nil)
            return nil
        }
        return session
    }

    public func pair(request: PairingRequest) async throws -> PairingResponse {
        try pair(request: request, now: Date())
    }

    public func pair(request: PairingRequest, now: Date) throws -> PairingResponse {
        let trimmedName = request.clientName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, trimmedName.count <= 128 else {
            throw AuthError.invalidClientName
        }

        guard let session = activeSession else {
            throw AuthError.pairingInactive
        }

        if session.isExpired(at: now) {
            expiryTask?.cancel()
            expiryTask = nil
            activeSession = nil
            onPairingSessionChanged?(nil)
            throw AuthError.pinExpired
        }

        let trimmedPin = request.pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.constantTimeEqual(trimmedPin, session.pin) else {
            let newFailures = session.failedAttempts + 1
            if newFailures >= session.maxFailedAttempts {
                expiryTask?.cancel()
                expiryTask = nil
                activeSession = nil
                onPairingSessionChanged?(nil)
                throw AuthError.tooManyAttempts
            }
            let updated = PairingSession(
                pin: session.pin,
                createdAt: session.createdAt,
                expiresAt: session.expiresAt,
                failedAttempts: newFailures,
                maxFailedAttempts: session.maxFailedAttempts
            )
            activeSession = updated
            onPairingSessionChanged?(updated)
            throw AuthError.invalidPin(remainingAttempts: updated.remainingAttempts)
        }

        // Single-use PIN consumed immediately on success.
        expiryTask?.cancel()
        expiryTask = nil
        activeSession = nil
        onPairingSessionChanged?(nil)

        let rawToken = FileLocalAuthTokenStore.generateSecureToken(byteCount: 32)
        let hashHex = Self.sha256Hex(rawToken)
        let clientId = UUID().uuidString.lowercased()
        let stored = StoredClient(
            clientId: clientId,
            clientName: trimmedName,
            clientType: request.clientType,
            tokenHashHex: hashHex,
            createdAt: now,
            lastSeenAt: now
        )
        clients.append(stored)
        lastSavedLastSeenAt[clientId] = now
        saveClients()
        onClientsChanged?(listClients())

        return PairingResponse(
            clientId: clientId,
            token: rawToken,
            serverId: serverId,
            serverName: serverName
        )
    }

    // MARK: - Bearer Verification & Client Management

    public func authenticate(bearerToken: String, isLoopback: Bool) async -> AuthenticatedClient? {
        authenticate(bearerToken: bearerToken, isLoopback: isLoopback, now: Date())
    }

    public func authenticate(bearerToken: String, isLoopback: Bool = true, now: Date) -> AuthenticatedClient? {
        let trimmed = bearerToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let candidateHash = Self.sha256Hex(trimmed)

        if isLoopback, let localHash = localTokenHashHex, Self.constantTimeEqual(candidateHash, localHash) {
            return .local
        }

        var matchedIndex: Int?
        for idx in clients.indices {
            if Self.constantTimeEqual(candidateHash, clients[idx].tokenHashHex) {
                matchedIndex = idx
            }
        }

        guard let index = matchedIndex else { return nil }
        clients[index].lastSeenAt = now
        let info = clients[index].info

        let lastSaved = lastSavedLastSeenAt[info.clientId] ?? .distantPast
        if now.timeIntervalSince(lastSaved) >= 60.0 {
            lastSavedLastSeenAt[info.clientId] = now
            saveClients()
            onClientsChanged?(listClients())
        }

        return .paired(info)
    }

    public func listClients() -> [ClientInfo] {
        clients
            .map(\.info)
            .sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    public func revokeClient(id: String) -> Bool {
        guard let idx = clients.firstIndex(where: { $0.clientId == id }) else {
            return false
        }
        clients.remove(at: idx)
        lastSavedLastSeenAt.removeValue(forKey: id)
        saveClients()
        onClientRevoked?(id)
        onClientsChanged?(listClients())
        return true
    }

    // MARK: - Helpers

    public static func sha256Hex(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    private static func generateSixDigitPIN() -> String {
        // Rejection sampling eliminates modulo bias using CSPRNG bytes.
        let limit: UInt32 = 1_000_000
        let threshold = UInt32.max - (UInt32.max % limit)
        var value: UInt32 = 0
        while true {
            let status = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &value)
            precondition(status == errSecSuccess, "SecRandomCopyBytes failed with status \(status)")
            if value < threshold {
                return String(format: "%06u", value % limit)
            }
        }
    }

    private func saveClients() {
        let fm = FileManager.default
        let dir = storageURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let payload = StoredClientsFile(version: 1, clients: clients)
            let data = try encoder.encode(payload)
            try FileLocalAuthTokenStore.writeFileAtomically(data: data, to: storageURL, permissions: 0o600)
        } catch {
            // Non-fatal: keep in-memory state consistent if disk is temporarily read-only.
        }
    }

    private static func loadClients(from url: URL, decoder: JSONDecoder) -> [StoredClient] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        if let wrapped = try? decoder.decode(StoredClientsFile.self, from: data) {
            return wrapped.clients
        }
        return []
    }
}
