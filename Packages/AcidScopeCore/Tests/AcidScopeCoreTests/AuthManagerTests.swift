import AcidScopeProtocol
import Foundation
import Testing
@testable import AcidScopeControl

struct AuthManagerTests {
    @Test func pinLifecycleExpiryLockoutAndHashedPersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-auth-tests-\(UUID().uuidString)", isDirectory: true)
        let storageURL = tempDir.appendingPathComponent("paired-clients.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let auth = AuthManager(
            serverId: "server-123",
            serverName: "Test Mac",
            storageURL: storageURL,
            pairingTTL: 120,
            maxFailedAttempts: 5
        )

        let t0 = Date(timeIntervalSince1970: 1_750_000_000)

        // No active session
        do {
            _ = try await auth.pair(request: PairingRequest(pin: "123456", clientName: "CLI", clientType: .cli), now: t0)
            Issue.record("Expected pairingInactive error")
        } catch let error as AuthError {
            #expect(error == .pairingInactive)
        }

        // Start session and verify 6-digit numeric PIN
        let session = await auth.startPairingSession(now: t0)
        #expect(session.pin.count == 6)
        #expect(session.pin.allSatisfy { $0.isNumber })
        #expect(session.expiresAt == t0.addingTimeInterval(120))

        // Expired PIN rejected
        do {
            _ = try await auth.pair(
                request: PairingRequest(pin: session.pin, clientName: "iPhone", clientType: .ios),
                now: t0.addingTimeInterval(121)
            )
            Issue.record("Expected pinExpired error")
        } catch let error as AuthError {
            #expect(error == .pinExpired)
        }

        // 5 failed attempts trigger lockout
        let session2 = await auth.startPairingSession(now: t0)
        let wrongPin = session2.pin == "000000" ? "999999" : "000000"
        for attempt in 1...4 {
            do {
                _ = try await auth.pair(
                    request: PairingRequest(pin: wrongPin, clientName: "Attacker", clientType: .cli),
                    now: t0
                )
                Issue.record("Expected invalidPin on attempt \(attempt)")
            } catch let error as AuthError {
                #expect(error == .invalidPin(remainingAttempts: 5 - attempt))
            }
        }
        do {
            _ = try await auth.pair(
                request: PairingRequest(pin: wrongPin, clientName: "Attacker", clientType: .cli),
                now: t0
            )
            Issue.record("Expected tooManyAttempts on attempt 5")
        } catch let error as AuthError {
            #expect(error == .tooManyAttempts)
        }
        #expect(await auth.currentPairingSession(now: t0) == nil)

        // Valid pairing succeeds, is single-use, and persists only SHA-256 hash
        let session3 = await auth.startPairingSession(now: t0)
        let paired = try await auth.pair(
            request: PairingRequest(pin: session3.pin, clientName: "Alex's iPhone", clientType: .ios),
            now: t0
        )
        #expect(paired.serverId == "server-123")
        #expect(paired.serverName == "Test Mac")
        #expect(!paired.token.isEmpty)

        // Reusing PIN fails
        do {
            _ = try await auth.pair(
                request: PairingRequest(pin: session3.pin, clientName: "Replay", clientType: .cli),
                now: t0
            )
            Issue.record("Expected pairingInactive after single-use PIN")
        } catch let error as AuthError {
            #expect(error == .pairingInactive)
        }

        // Disk file must NOT contain plaintext token, only SHA-256 hash
        let rawJSON = try String(contentsOf: storageURL, encoding: .utf8)
        #expect(!rawJSON.contains(paired.token))
        #expect(rawJSON.contains(AuthManager.sha256Hex(paired.token)))

        // POSIX permissions 0600
        let attrs = try FileManager.default.attributesOfItem(atPath: storageURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // Reload from disk preserves paired client auth
        let reloaded = AuthManager(serverId: "server-123", serverName: "Test Mac", storageURL: storageURL)
        let authResult = await reloaded.authenticate(bearerToken: paired.token, now: t0.addingTimeInterval(10))
        if case .paired(let info) = authResult {
            #expect(info.clientId == paired.clientId)
            #expect(info.clientName == "Alex's iPhone")
        } else {
            Issue.record("Expected paired client after reload")
        }

        // Revocation invalidates token immediately
        #expect(await reloaded.revokeClient(id: paired.clientId) == true)
        #expect(await reloaded.authenticate(bearerToken: paired.token, now: t0.addingTimeInterval(11)) == nil)
        #expect(await reloaded.listClients().isEmpty)
    }

    @Test func localAuthTokenStoreWrites0600FilesAndAppGroupPayload() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-localtoken-\(UUID().uuidString)", isDirectory: true)
        let tokenURL = tempDir.appendingPathComponent("config/local.token")
        let appGroupDir = tempDir.appendingPathComponent("appgroup", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = FileLocalAuthTokenStore(localTokenURL: tokenURL, appGroupDirectory: appGroupDir)
        let token1 = try await store.loadOrCreateLocalToken(port: 8765)
        #expect(token1.count >= 32)

        // Second load returns same token
        let token2 = try await store.loadOrCreateLocalToken(port: 9001)
        #expect(token1 == token2)

        let rawAttrs = try FileManager.default.attributesOfItem(atPath: tokenURL.path)
        #expect((rawAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let widgetAuthURL = appGroupDir.appendingPathComponent("widget-auth.json")
        let widgetAttrs = try FileManager.default.attributesOfItem(atPath: widgetAuthURL.path)
        #expect((widgetAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let widgetJSON = try String(contentsOf: widgetAuthURL, encoding: .utf8)
        #expect(widgetJSON.contains(token1))
        #expect(widgetJSON.contains("9001"))

        let rotated = try await store.rotateToken(port: 9001)
        #expect(rotated != token1)
        #expect(await store.currentToken() == rotated)
    }

    @Test func pairingSessionAutoExpiresAndNotifiesCallback() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-auth-expiry-\(UUID().uuidString)", isDirectory: true)
        let storageURL = tempDir.appendingPathComponent("paired-clients.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let auth = AuthManager(
            serverId: "server-exp",
            serverName: "Expiry Mac",
            storageURL: storageURL,
            pairingTTL: 0.2,
            maxFailedAttempts: 5
        )

        let events = EventBox()
        await auth.setCallbacks(
            onClientsChanged: nil,
            onPairingSessionChanged: { session in
                events.append(session != nil)
            },
            onClientRevoked: nil
        )

        _ = await auth.startPairingSession()
        #expect(events.values == [true])

        try await Task.sleep(for: .milliseconds(350))
        #expect(events.values == [true, false])
        #expect(await auth.currentPairingSession() == nil)
    }

    @Test func appGroupCandidatesNormalizeDeduplicateAndFilterPlaceholders() {
        let candidates = FileLocalAuthTokenStore.appGroupCandidates(
            entitlementGroups: [
                "$(TeamIdentifierPrefix)com.acidscope.shared",
                " ABCDE12345.com.acidscope.shared ",
                "",
                "group.com.acidscope.shared"
            ],
            teamIdentifierPrefix: "ABCDE12345"
        )
        #expect(candidates == [
            "ABCDE12345.com.acidscope.shared",
            "group.com.acidscope.shared"
        ])

        let withPlaceholderPrefix = FileLocalAuthTokenStore.appGroupCandidates(
            entitlementGroups: [],
            teamIdentifierPrefix: "$(TeamIdentifierPrefix)"
        )
        #expect(withPlaceholderPrefix == ["group.com.acidscope.shared"])

        let withDottedPrefix = FileLocalAuthTokenStore.appGroupCandidates(
            entitlementGroups: ["TEAM99999.custom.shared"],
            teamIdentifierPrefix: "TEAM99999."
        )
        #expect(withDottedPrefix == [
            "TEAM99999.custom.shared",
            "TEAM99999.com.acidscope.shared",
            "group.com.acidscope.shared"
        ])
    }

    @Test func localTokenOnlyAuthenticatesOnLoopbackWhilePairedTokensWorkEverywhere() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("acidscope-auth-loopback-\(UUID().uuidString)", isDirectory: true)
        let storageURL = tempDir.appendingPathComponent("paired-clients.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let auth = AuthManager(serverId: "srv-loop", serverName: "Loop Mac", storageURL: storageURL)
        await auth.setLocalToken("local-secret-token")

        let t0 = Date(timeIntervalSince1970: 1_750_000_000)
        #expect(await auth.authenticate(bearerToken: "local-secret-token", isLoopback: true, now: t0) == .local)
        #expect(await auth.authenticate(bearerToken: "local-secret-token", isLoopback: false, now: t0) == nil)

        let session = await auth.startPairingSession(now: t0)
        let paired = try await auth.pair(
            request: PairingRequest(pin: session.pin, clientName: "LAN iPhone", clientType: .ios),
            now: t0
        )

        if case .paired(let info) = await auth.authenticate(bearerToken: paired.token, isLoopback: true, now: t0) {
            #expect(info.clientId == paired.clientId)
        } else {
            Issue.record("Expected paired token to authenticate on loopback")
        }

        if case .paired(let info) = await auth.authenticate(bearerToken: paired.token, isLoopback: false, now: t0) {
            #expect(info.clientId == paired.clientId)
        } else {
            Issue.record("Expected paired token to authenticate on non-loopback")
        }
    }

    @Test func loopbackIPCheckMatchesOnlyLoopbackAddresses() {
        #expect(ControlAPIServer.isLoopbackIP("127.0.0.1") == true)
        #expect(ControlAPIServer.isLoopbackIP("127.1.2.3") == true)
        #expect(ControlAPIServer.isLoopbackIP("::1") == true)
        #expect(ControlAPIServer.isLoopbackIP("0:0:0:0:0:0:0:1") == true)
        #expect(ControlAPIServer.isLoopbackIP("::ffff:127.0.0.1") == true)
        #expect(ControlAPIServer.isLoopbackIP("::FFFF:127.0.0.1") == true)

        #expect(ControlAPIServer.isLoopbackIP(nil) == false)
        #expect(ControlAPIServer.isLoopbackIP("") == false)
        #expect(ControlAPIServer.isLoopbackIP("192.168.1.42") == false)
        #expect(ControlAPIServer.isLoopbackIP("10.0.0.5") == false)
        #expect(ControlAPIServer.isLoopbackIP("fe80::1") == false)
        #expect(ControlAPIServer.isLoopbackIP("::ffff:192.168.1.42") == false)
    }
}

private final class EventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Bool] = []

    var values: [Bool] {
        lock.withLock { storage }
    }

    func append(_ value: Bool) {
        lock.withLock { storage.append(value) }
    }
}
