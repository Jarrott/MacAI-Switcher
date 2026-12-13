import Foundation
import XCTest

@testable import AISwitcher

/// Exercises the production discovery/usage/manager chain using synthetic accounts only.
@MainActor
final class ClaudeSessionRecoveryTests: XCTestCase {
    private struct Fixture: Sendable {
        let directory: URL
        let live: URL
        let settings: URL
        let store: ClaudeCredentialStore
        let original: ClaudeAuth
        let account: Account

        init(now: Date = Date(), expiresIn: TimeInterval = -300) throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString)
            live = directory.appendingPathComponent("live.json")
            settings = directory.appendingPathComponent("settings.json")
            store = ClaudeCredentialStore(
                snapshotsDir: directory.appendingPathComponent("snapshots"), fileURL: live,
                readKeychain: { nil }, saveKeychain: { _ in false },
                profiles: ClaudeProfileStore(fileURL: settings))
            let identity = ClaudeAccountIdentity(
                accountUUID: "synthetic-account", email: "test@example.com")
            original = ClaudeAuth(
                oauth: .init(
                    accessToken: "access-0", refreshToken: "refresh-0",
                    expiresAt: now.addingTimeInterval(expiresIn).timeIntervalSince1970 * 1_000),
                accountIdentity: identity)
            let data = try JSONEncoder().encode(original)
            let snapshot = try XCTUnwrap(store.snapshot(data: data, accountID: identity.accountID))
            account = Account(
                provider: .claude, label: "Test", plan: .pro,
                accountID: identity.accountID, credentialSnapshot: snapshot)
            try SecureFileWriter.write(data, to: live)
            struct Settings: Encodable { let oauthAccount: ClaudeAccountIdentity }
            try SecureFileWriter.write(
                JSONEncoder().encode(Settings(oauthAccount: identity)), to: settings)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }

        func rotated() -> ClaudeAuth {
            var next = original
            next.oauth?.accessToken = "access-1"
            next.oauth?.refreshToken = "refresh-1"
            next.oauth?.expiresAt = Date().addingTimeInterval(28_800).timeIntervalSince1970 * 1_000
            return next
        }

        func saved() throws -> ClaudeAuth {
            let url = store.snapshotsDir.appendingPathComponent(
                try XCTUnwrap(account.credentialSnapshot))
            return try JSONDecoder().decode(ClaudeAuth.self, from: Data(contentsOf: url))
        }
    }

    private actor Server {
        var responses: [(Int, String)]
        var requests: [URLRequest] = []
        let headers: [String: String]
        init(_ responses: [(Int, String)], headers: [String: String] = [:]) {
            self.responses = responses
            self.headers = headers
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            guard !responses.isEmpty else { throw ClaudeAuthError.invalidResponse }
            let (status, body) = responses.removeFirst()
            return (
                Data(body.utf8),
                HTTPURLResponse(
                    url: request.url!, statusCode: status,
                    httpVersion: nil, headerFields: headers)!
            )
        }
    }

    private let usage = #"{"five_hour":{"utilization":25},"seven_day":{"utilization":60}}"#

    /// A rate-limited operation, including manual retries, waits for the server deadline without HTTP.
    func testRetryAfterBlocksPollingUntilDeadline() async throws {
        let fixture = try Fixture(expiresIn: 28_800)
        defer { fixture.cleanUp() }
        let clock = Clock(Date(timeIntervalSince1970: 1_900_000_000))
        let server = Server([(429, "{}"), (200, usage)], headers: ["Retry-After": "3600"])
        let coordinator = ClaudeUsageCoordinator(
            operation: { account in
                try await UsageService.fetchClaude(
                    account, store: fixture.store,
                    now: { clock.value }, transport: server.send)
            }, now: { clock.value })
        let deadline = clock.value.addingTimeInterval(3600)
        for offset in [0.0, 0.0, 3599.0] {
            clock.value = deadline.addingTimeInterval(offset - 3600)
            do {
                _ = try await coordinator.fetch(for: fixture.account)
                XCTFail("Expected rate-limit hold")
            } catch ClaudeAuthError.rateLimited(let retryAt) {
                XCTAssertEqual(retryAt, deadline)
            }
        }
        var requests = await server.requests
        XCTAssertEqual(requests.count, 1)
        clock.value = deadline
        let result = try await coordinator.fetch(for: fixture.account)
        XCTAssertEqual(result.fiveHour.usedFraction, 0.25)
        requests = await server.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
    }

    /// Both automatic and manual entry points retain cached usage until the local 24-hour cap,
    /// then fetch a new payload/timestamp and clear the error without exchanging shared tokens.
    func testExcessiveRetryAfterRecoversAfterMaximumWait() async throws {
        for header in ["999999999999", "Fri, 31 Dec 9999 23:59:59 GMT"] {
            for manualRecovery in [false, true] {
                let clock = Clock(Date(timeIntervalSince1970: 1_900_000_000))
                let fixture = try Fixture(now: clock.value, expiresIn: 28_800)
                defer { fixture.cleanUp() }
                let server = Server(
                    [(200, usage), (429, "{}"), (200, #"{"five_hour":{"utilization":75}}"#)],
                    headers: ["Retry-After": header])
                let coordinator = ClaudeUsageCoordinator(
                    operation: { account in
                        try await UsageService.fetchClaude(
                            account, store: fixture.store,
                            now: { clock.value }, transport: server.send)
                    }, now: { clock.value })
                let manager = isolatedAccountsManager(
                    at: fixture.directory, ephemeral: true, claudeStore: fixture.store
                ) {
                    try await coordinator.fetch(for: $0)
                }
                let account = try await manager.importCredentialData(
                    provider: .claude, data: JSONEncoder().encode(fixture.original)
                ).account
                await manager.refreshAll()
                let cached = try XCTUnwrap(manager.accounts.first?.usage)
                clock.value = clock.value.addingTimeInterval(60)
                await manager.refreshAll()
                let deadline = clock.value.addingTimeInterval(86_400)
                XCTAssertEqual(
                    manager.refreshError(for: account),
                    ClaudeAuthError.rateLimited(deadline).displayMessage)
                for remaining in [86_400.0, 1.0] {
                    clock.value = deadline.addingTimeInterval(-remaining)
                    await manager.refreshAll()
                    await manager.refreshAll(retryingRejectedLogins: true)
                    let requests = await server.requests
                    XCTAssertEqual(
                        requests.count, 2, "No GET is allowed before the capped deadline")
                    XCTAssertEqual(manager.accounts.first?.usage, cached)
                    XCTAssertNotNil(manager.refreshError(for: account))
                }
                clock.value = deadline.addingTimeInterval(1)
                await manager.refreshAll(retryingRejectedLogins: manualRecovery)
                let requests = await server.requests
                XCTAssertEqual(requests.count, 3, "The capped wait must release a new usage GET")
                XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
                XCTAssertEqual(manager.accounts.first?.usage.fiveHour.usedFraction, 0.75)
                XCTAssertEqual(manager.accounts.first?.usage.fetchedAt, clock.value)
                XCTAssertNil(manager.refreshError(for: account))
                XCTAssertFalse(manager.isRefreshing)
            }
        }
    }

    /// A zero delay is valid: a 429 returns once, and only the next poll/manual action sends another GET.
    func testRetryAfterZeroDoesNotStartAnInternalRetryLoop() async throws {
        let fixture = try Fixture(expiresIn: 28_800)
        defer { fixture.cleanUp() }
        let clock = Clock(Date(timeIntervalSince1970: 1_900_000_000))
        let server = Server([(429, "{}"), (200, usage)], headers: ["Retry-After": "0"])
        let coordinator = ClaudeUsageCoordinator(
            operation: { account in
                try await UsageService.fetchClaude(
                    account, store: fixture.store, now: { clock.value }, transport: server.send)
            }, now: { clock.value })
        let manager = isolatedAccountsManager(
            at: fixture.directory, ephemeral: true, claudeStore: fixture.store
        ) {
            try await coordinator.fetch(for: $0)
        }
        let account = try await manager.importCredentialData(
            provider: .claude, data: JSONEncoder().encode(fixture.original)
        ).account
        await manager.refreshAll()
        var requests = await server.requests
        XCTAssertEqual(requests.count, 1, "A zero delay must not retry inside the failed operation")
        XCTAssertNotNil(manager.refreshError(for: account))
        XCTAssertFalse(manager.isRefreshing)
        await manager.refreshAll(retryingRejectedLogins: true)
        requests = await server.requests
        XCTAssertEqual(
            requests.count, 2, "The next explicit request may run without advancing time")
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
        XCTAssertEqual(manager.accounts.first?.usage.fiveHour.usedFraction, 0.25)
        XCTAssertNil(manager.refreshError(for: account))
    }

    /// Refresh metadata can establish a known login limit; access-token expiry alone cannot.
    func testUsage401DistinguishesRenewableAndEndedLoginMetadata() async throws {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        for state in ["missing", "ended", "renewable"] {
            let fixture = try Fixture(now: now)
            defer { fixture.cleanUp() }
            var saved = fixture.original
            if state == "missing" { saved.oauth?.refreshToken = nil }
            saved.oauth?.refreshTokenExpiresAt =
                now.addingTimeInterval(state == "ended" ? -1 : 3600).timeIntervalSince1970 * 1_000
            _ = fixture.store.snapshot(
                data: try JSONEncoder().encode(saved),
                accountID: try XCTUnwrap(fixture.account.accountID))
            try SecureFileWriter.write(JSONEncoder().encode(saved), to: fixture.live)
            let server = Server([(401, "{}")])
            do {
                _ = try await UsageService.fetchClaude(
                    fixture.account, store: fixture.store,
                    now: { now }, transport: server.send)
                XCTFail("Expected usage authorization failure")
            } catch ClaudeAuthError.loginRequiredForRequest(let accountID, let fingerprint) {
                XCTAssertNotEqual(state, "renewable")
                XCTAssertEqual(accountID, fixture.account.id)
                XCTAssertTrue(fingerprint == ClaudeCredentialStore.fingerprint(saved))
            } catch ClaudeAuthError.waitingForCLI { XCTAssertEqual(state, "renewable") }
            let requests = await server.requests
            XCTAssertEqual(requests.count, 1)
            XCTAssertEqual(requests.first?.httpMethod, "GET")
        }
    }

    /// Unknown schema and unavailable quota remain different from a real zero or a permission failure.
    func testUsagePayloadValidationPreservesUnknownAndZero() throws {
        for value: [String: Any] in [
            [:], ["five_hour": [:]],
            ["five_hour": ["utilization": true]], ["five_hour": ["utilization": 101]],
        ] {
            XCTAssertThrowsError(try UsageService.validatedClaudeUsage(value)) { error in
                guard case ClaudeAuthError.invalidUsageResponse = error else {
                    return XCTFail("Wrong category")
                }
            }
        }
        XCTAssertThrowsError(
            try UsageService.validatedClaudeUsage(["five_hour": NSNull(), "seven_day": NSNull()])
        ) { error in
            guard case ClaudeAuthError.usageUnavailable = error else {
                return XCTFail("Wrong category")
            }
        }
        let zero = try UsageService.validatedClaudeUsage([
            "five_hour": ["utilization": 0], "seven_day": NSNull(),
        ])
        XCTAssertEqual(zero.fiveHour.usedFraction, 0)
        XCTAssertNil(zero.sevenDay.usedFraction)
    }

    /// Preserve valid zero/normal delays, cap extreme finite values before Date arithmetic,
    /// and keep the existing fallback for missing, negative, malformed or non-finite headers.
    func testRetryAfterDateAndInvalidHeader() {
        let now = Date(timeIntervalSince1970: 0)
        let cases: [(String?, TimeInterval)] = [
            ("0", 0), ("120", 120), ("Thu, 01 Jan 1970 00:03:00 GMT", 180),
            ("Thu, 01 Jan 1970 01:00:00 GMT", 3600), ("86400", 86_400), ("86401", 86_400),
            ("999999999999", 86_400), (String(Double.greatestFiniteMagnitude), 86_400),
            ("Fri, 31 Dec 9999 23:59:59 GMT", 86_400),
            ("bad", 300), ("-1", 300), ("NaN", 300), ("inf", 300), ("1e999", 300), (nil, 300),
        ]
        for (header, expected) in cases {
            let response = HTTPURLResponse(
                url: URL(string: "https://example.invalid/usage")!, statusCode: 429,
                httpVersion: nil, headerFields: header.map { ["Retry-After": $0] })!
            XCTAssertEqual(
                ClaudeOAuthService.retryDate(response, now: now), now.addingTimeInterval(expected))
        }
    }

    /// The shared test clock changes only synthetic request time, never the system clock.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date: Date
        init(_ date: Date) { self.date = date }
        var value: Date {
            get { lock.withLock { date } }
            set { lock.withLock { date = newValue } }
        }
    }

    /// A successful HTTP status without quota data must not erase the previous valid reading.
    func testEmptySuccessCannotEraseCachedUsage() async throws {
        let fixture = try Fixture(expiresIn: 28_800)
        defer { fixture.cleanUp() }
        let server = Server([(200, usage), (200, "{}")])
        let manager = isolatedAccountsManager(
            at: fixture.directory, ephemeral: true, claudeStore: fixture.store
        ) { account in
            try await UsageService.fetchClaude(
                account, store: fixture.store, transport: server.send)
        }
        let account = try await manager.importCredentialData(
            provider: .claude,
            data: JSONEncoder().encode(fixture.original)
        ).account
        await manager.refreshAll()
        let successful = manager.accounts.first?.usage
        await manager.refreshAll()
        XCTAssertNotNil(manager.refreshError(for: account))
        XCTAssertEqual(
            manager.accounts.first?.usage, successful,
            "An unknown schema cannot become a fresh successful reading")
    }

    /// Concurrent requests coalesce per account without rotating either shared chain or live slot.
    func testConcurrentAccountsReadIndependentlyWithoutRotating() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        var otherAuth = fixture.original
        otherAuth.oauth?.accessToken = "other-access-0"
        otherAuth.oauth?.refreshToken = "other-refresh-0"
        otherAuth.accountIdentity = ClaudeAccountIdentity(accountUUID: "other-account")
        let filename = try XCTUnwrap(
            fixture.store.snapshot(
                data: JSONEncoder().encode(otherAuth),
                accountID: "claude-other-account"))
        let other = Account(
            provider: .claude, label: "Other", plan: .pro,
            accountID: "claude-other-account", credentialSnapshot: filename)
        let firstServer = Server([(200, usage)])
        let otherServer = Server([(200, usage)])
        let coordinator = ClaudeUsageCoordinator { account in
            try await Task.sleep(for: .milliseconds(50))
            let server = account.id == other.id ? otherServer : firstServer
            return try await UsageService.fetchClaude(
                account, store: fixture.store, transport: server.send)
        }
        try await withThrowingTaskGroup(of: Usage.self) { group in
            for _ in 0..<8 {
                for account in [fixture.account, other] {
                    group.addTask { try await coordinator.fetch(for: account) }
                }
            }
            for try await result in group { XCTAssertEqual(result.fiveHour.usedFraction, 0.25) }
        }
        let firstRequests = await firstServer.requests
        let otherRequests = await otherServer.requests
        XCTAssertEqual(firstRequests.count, 1)
        XCTAssertEqual(otherRequests.count, 1)
        XCTAssertEqual(
            try fixture.store.auth(for: fixture.account).oauth?.refreshToken, "refresh-0")
        XCTAssertEqual(try fixture.store.auth(for: other).oauth?.refreshToken, "other-refresh-0")
        XCTAssertEqual(fixture.store.currentAuth()?.accessToken, "access-0")
    }

    /// Usage network failure never replaces shared tokens and remains recoverable next cycle.
    func testUsageNetworkFailureLeavesCredentialsIntact() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        do {
            _ = try await UsageService.fetchClaude(
                fixture.account, store: fixture.store,
                transport: { _ in throw ClaudeAuthError.network })
            XCTFail("Expected network failure")
        } catch ClaudeAuthError.network {}
        XCTAssertEqual(try fixture.saved().oauth?.refreshToken, "refresh-0")
        let server = Server([(200, usage)])
        let result = try await UsageService.fetchClaude(
            fixture.account, store: fixture.store,
            transport: server.send)
        XCTAssertEqual(result.fiveHour.usedFraction, 0.25)
    }

    /// A transient status cannot become a permanent logout merely because its body names invalid_grant.
    func testRefreshTransientStatusDoesNotLatchEvenWithOAuthErrorBody() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        for status in [403, 429, 503] {
            let server = Server([(status, #"{"error":"invalid_grant"}"#)])
            do {
                _ = try await ClaudeOAuthService.refresh(
                    auth: fixture.original, transport: server.send)
                XCTFail("Expected a retryable refresh error")
            } catch ClaudeAuthError.refreshHTTP(let actual) {
                XCTAssertEqual(actual, status)
            } catch {
                XCTFail("A non-400/401 HTTP response must not be treated as a revoked credential")
            }
        }
    }

    /// CLI logout or a failed CLI refresh may leave an empty OAuth block, which is not a rotation.
    func testEmptyLiveOAuthNeverReplacesManagedLogin() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try SecureFileWriter.write(
            Data(#"{"claudeAiOauth":{"accessToken":"","refreshToken":""}}"#.utf8), to: fixture.live)
        XCTAssertEqual(try fixture.store.auth(for: fixture.account).accessToken, "access-0")
        XCTAssertEqual(try fixture.saved().oauth?.refreshToken, "refresh-0")
    }

    /// Advances across four synthetic 8-hour TTLs; only the simulated CLI publishes replacements.
    /// This verifies restart/sleep adoption, not an actual 32-hour provider run or a fixed provider TTL.
    func testPublishedCLIRotationsSurviveRestartAndLongSleepGaps() async throws {
        let start = Date(timeIntervalSince1970: 1_900_000_000)
        let fixture = try Fixture(now: start, expiresIn: 28_800)
        defer { fixture.cleanUp() }
        let server = Server(Array(repeating: (200, usage), count: 5))
        for generation in 0...4 {
            let current = start.addingTimeInterval(Double(generation) * 28_801)
            var published = fixture.original
            published.oauth?.accessToken = "access-\(generation)"
            published.oauth?.refreshToken = "refresh-\(generation)"
            published.oauth?.expiresAt =
                current.addingTimeInterval(28_800).timeIntervalSince1970 * 1_000
            try SecureFileWriter.write(JSONEncoder().encode(published), to: fixture.live)
            let restarted = ClaudeCredentialStore(
                snapshotsDir: fixture.store.snapshotsDir, fileURL: fixture.live,
                readKeychain: { nil }, saveKeychain: { _ in false },
                profiles: ClaudeProfileStore(fileURL: fixture.settings))
            XCTAssertEqual(restarted.resolveLiveAccount()?.accountID, fixture.account.accountID)
            let result = try await UsageService.fetchClaude(
                fixture.account, store: restarted,
                now: { current }, transport: server.send)
            XCTAssertEqual(result.fiveHour.usedFraction, 0.25)
            XCTAssertEqual(try fixture.saved().oauth?.refreshToken, "refresh-\(generation)")
            XCTAssertEqual(
                try fixture.saved().accessTokenExpiry, current.addingTimeInterval(28_800))
            XCTAssertEqual(restarted.currentAuth()?.accessToken, "access-\(generation)")
        }
        let requests = await server.requests
        XCTAssertEqual(requests.count, 5)
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
    }

    /// Even with clock skew, a usage 401 cannot grant ownership of the shared refresh chain.
    func testServer401DoesNotTriggerSharedRefreshWhenClockIsBehind() async throws {
        let start = Date(timeIntervalSince1970: 1_900_000_000)
        let fixture = try Fixture(now: start, expiresIn: 28_800)
        defer { fixture.cleanUp() }
        let behind = start.addingTimeInterval(-86_400)
        let server = Server([(401, "{}")])
        do {
            _ = try await UsageService.fetchClaude(
                fixture.account, store: fixture.store,
                now: { behind }, transport: server.send)
            XCTFail("Expected waiting for shared credentials")
        } catch ClaudeAuthError.waitingForCLI {}
        XCTAssertEqual(try fixture.saved().accessTokenExpiry, fixture.original.accessTokenExpiry)
        let requests = await server.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET"])
    }

    /// Rate limits, forbidden responses and transport failure preserve cached usage and remain retryable.
    func testTransientFailuresKeepUsageAndRecoverAutomatically() async throws {
        for status in [403, 429, 503] {
            let fixture = try Fixture(expiresIn: 28_800)
            defer { fixture.cleanUp() }
            let server = Server([(200, usage), (status, "{}"), (200, usage)])
            let manager = isolatedAccountsManager(
                at: fixture.directory, ephemeral: true, claudeStore: fixture.store
            ) { account in
                try await UsageService.fetchClaude(
                    account, store: fixture.store, transport: server.send)
            }
            let account = try await manager.importCredentialData(
                provider: .claude,
                data: JSONEncoder().encode(fixture.original)
            ).account
            await manager.refreshAll()
            let fetchedAt = manager.accounts.first?.usage.fetchedAt
            await manager.refreshAll()
            XCTAssertNotNil(manager.refreshError(for: account))
            XCTAssertEqual(manager.accounts.first?.usage.fetchedAt, fetchedAt)
            XCTAssertEqual(manager.accounts.first?.usage.fiveHour.usedFraction, 0.25)
            await manager.refreshAll()
            XCTAssertNil(manager.refreshError(for: account))
            let requests = await server.requests
            XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
        }
    }

    /// A restart discovers the stale live copy before usage; it must not destroy a saved rotation.
    func testStartupDiscoveryPreservesRotationAfterFailedLiveWrite() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let raw = try JSONEncoder().encode(fixture.original)
        let denied = ClaudeCredentialStore(
            snapshotsDir: fixture.store.snapshotsDir, fileURL: fixture.live,
            readKeychain: { raw }, saveKeychain: { _ in false },
            profiles: ClaudeProfileStore(fileURL: fixture.settings))
        XCTAssertThrowsError(
            try denied.persistRefreshedAuth(
                base: fixture.original,
                updated: fixture.rotated(), snapshot: fixture.account.credentialSnapshot))
        XCTAssertEqual(try fixture.saved().oauth?.refreshToken, "refresh-1")

        _ = denied.resolveLiveAccount()

        XCTAssertEqual(
            try fixture.saved().oauth?.refreshToken, "refresh-1",
            "Startup must retain the durable rotation even when live repair is still denied")
        let recovered = try fixture.store.auth(for: fixture.account)
        XCTAssertEqual(recovered.accessToken, "access-1")
    }

    /// Same-generation startup must retain the predecessor when a stale Keychain later becomes readable.
    /// Covers legacy saved rotations and passive adoption of a CLI-updated fallback, without real Keychain I/O.
    func testFallbackDiscoveryThenKeychainRecoveryNeverRollsBack() async throws {
        for legacy in [true, false] {
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            let updated = fixture.rotated()
            if legacy {
                try fixture.store.persistRefreshedAuth(
                    base: fixture.original, updated: updated,
                    snapshot: fixture.account.credentialSnapshot)
            } else {
                try SecureFileWriter.write(JSONEncoder().encode(updated), to: fixture.live)
                _ = try fixture.store.auth(for: fixture.account)
            }
            let restarted = ClaudeCredentialStore(
                snapshotsDir: fixture.store.snapshotsDir, fileURL: fixture.live,
                readKeychain: { nil }, saveKeychain: { _ in false },
                profiles: ClaudeProfileStore(fileURL: fixture.settings))
            XCTAssertEqual(restarted.resolveLiveAccount()?.accountID, fixture.account.accountID)
            XCTAssertTrue(
                try fixture.saved().previousCredentialFingerprint
                    == ClaudeCredentialStore.fingerprint(fixture.original),
                "Same-generation discovery must preserve the predecessor marker")
            let old = try JSONEncoder().encode(fixture.original)
            let readable = ClaudeCredentialStore(
                snapshotsDir: fixture.store.snapshotsDir, fileURL: fixture.live,
                readKeychain: { old },
                saveKeychain: { _ in
                    XCTFail("Usage must not write live")
                    return false
                },
                profiles: ClaudeProfileStore(fileURL: fixture.settings))
            let server = Server([(200, usage)])
            let result = try await UsageService.fetchClaude(
                fixture.account, store: readable, transport: server.send)
            XCTAssertEqual(result.fiveHour.usedFraction, 0.25)
            XCTAssertTrue(
                try fixture.saved().accessToken == updated.accessToken,
                "The successor must survive stale Keychain recovery")
            let requests = await server.requests
            XCTAssertEqual(requests.map(\.httpMethod), ["GET"])
            XCTAssertTrue(
                requests.first?.value(forHTTPHeaderField: "Authorization")
                    == "Bearer \(try XCTUnwrap(updated.accessToken))",
                "Usage must read the saved successor")
        }
    }

    /// A known ended login is held, but live storage must still be checked before the timer skips it.
    func testAutomaticPollingReleasesEndedLoginHoldAfterExternalReplacement() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        var ended = fixture.original
        ended.oauth?.refreshTokenExpiresAt = 1_000
        let server = Server([(401, "{}"), (200, usage)])
        let manager = isolatedAccountsManager(
            at: fixture.directory, ephemeral: true, claudeStore: fixture.store
        ) { account in
            try await UsageService.fetchClaude(
                account, store: fixture.store, transport: server.send)
        }
        let account = try await manager.importCredentialData(
            provider: .claude, data: JSONEncoder().encode(ended)
        ).account
        await manager.refreshAll()
        await manager.refreshAll(retryingRejectedLogins: true)
        var requests = await server.requests
        XCTAssertEqual(
            requests.count, 1, "Manual refresh must honor the unchanged ended-login hold")
        XCTAssertNotNil(manager.refreshError(for: account))
        try SecureFileWriter.write(JSONEncoder().encode(fixture.rotated()), to: fixture.live)
        await manager.refreshAll()
        XCTAssertNil(manager.refreshError(for: account))
        XCTAssertEqual(manager.accounts.first?.usage.fiveHour.usedFraction, 0.25)
        requests = await server.requests
        XCTAssertEqual(
            requests.count, 2, "An external replacement must reach usage through the timer")
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
    }

    /// An access rejection while waiting for the CLI must recover after a same-account publication.
    func testAutomaticRefreshRecoversWhenCLIReplacesRejectedGeneration() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let server = Server([(401, "{}"), (200, usage)])
        let manager = isolatedAccountsManager(
            at: fixture.directory, ephemeral: true, claudeStore: fixture.store
        ) { account in
            try await UsageService.fetchClaude(
                account, store: fixture.store, transport: server.send)
        }
        let account = try await manager.importCredentialData(
            provider: .claude,
            data: JSONEncoder().encode(fixture.original)
        ).account
        await manager.refreshAll()
        XCTAssertNotNil(manager.refreshError(for: account))
        try SecureFileWriter.write(JSONEncoder().encode(fixture.rotated()), to: fixture.live)

        await manager.refreshAll()

        XCTAssertNil(
            manager.refreshError(for: account), "The timer must discover replacement credentials")
        XCTAssertEqual(manager.accounts.first?.usage.fiveHour.usedFraction, 0.25)
        let requests = await server.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(
            requests.last?.httpMethod, "GET", "The rejected refresh token must not be replayed")
    }

    /// One usage 401 after a CLI publication does not prove the new refresh token is revoked.
    func testUsage401AfterRotationDoesNotPermanentlyLatchFreshLogin() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let server = Server([(401, "{}"), (200, usage)])
        let manager = isolatedAccountsManager(
            at: fixture.directory, ephemeral: true, claudeStore: fixture.store
        ) { account in
            try await UsageService.fetchClaude(
                account, store: fixture.store, transport: server.send)
        }
        let account = try await manager.importCredentialData(
            provider: .claude,
            data: JSONEncoder().encode(fixture.original)
        ).account
        try SecureFileWriter.write(JSONEncoder().encode(fixture.rotated()), to: fixture.live)
        await manager.refreshAll()
        XCTAssertNotNil(manager.refreshError(for: account))

        await manager.refreshAll()

        XCTAssertNil(
            manager.refreshError(for: account),
            "A fresh token must be allowed to recover next cycle")
        XCTAssertEqual(manager.accounts.first?.usage.fiveHour.usedFraction, 0.25)
        let requests = await server.requests
        XCTAssertEqual(requests.filter { $0.httpMethod == "POST" }.count, 0)
        XCTAssertEqual(requests.count, 2)
    }
}
