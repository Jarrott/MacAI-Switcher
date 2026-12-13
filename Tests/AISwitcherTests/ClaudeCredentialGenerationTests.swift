import Foundation
import XCTest

@testable import AISwitcher

/// Independent review fixtures use the unchanged product chain and synthetic file/HTTP adapters.
@MainActor final class ClaudeCredentialGenerationTests: XCTestCase {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date(timeIntervalSince1970: 2_000_000_000)
        func now() -> Date { lock.withLock { date } }
        func advance(_ seconds: Double) { lock.withLock { date.addTimeInterval(seconds) } }
    }

    final class Keychain: @unchecked Sendable {
        let url: URL
        private let lock = NSLock()
        private var writes = 0
        init(_ url: URL) { self.url = url }
        func read() -> Data? { try? Data(contentsOf: url) }
        func save(_ data: Data) -> Bool {
            lock.withLock {
                writes += 1
                return false
            }
        }
        func writeCount() -> Int { lock.withLock { writes } }
    }

    /// Only this synthetic transport reads generated bearer strings; none are printed or persisted in logs.
    actor Server {
        private var expiredA = false
        private var getCount = 0
        private var postCount = 0
        private var successful = 0
        private var aRequests = 0
        private var bRequests = 0
        private var forbiddenRequests = 0
        func expireA() { expiredA = true }
        func counts() -> (get: Int, post: Int, success: Int, a: Int, b: Int, forbidden: Int) {
            (getCount, postCount, successful, aRequests, bRequests, forbiddenRequests)
        }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let status: Int
            let body: String
            if request.httpMethod == "POST" {
                postCount += 1
                status = 400
                body = #"{"error":"invalid_grant"}"#
            } else {
                getCount += 1
                let bearer = request.value(forHTTPHeaderField: "Authorization")
                if bearer == "Bearer review-access-a-1" {
                    aRequests += 1
                    status = expiredA ? 401 : 200
                    body = expiredA ? "{}" : #"{"five_hour":{"utilization":20}}"#
                } else if bearer == "Bearer review-access-a-2" {
                    aRequests += 1
                    status = 200
                    body = #"{"five_hour":{"utilization":75}}"#
                } else if bearer == "Bearer review-access-b-1" {
                    bRequests += 1
                    status = 200
                    body = #"{"five_hour":{"utilization":45}}"#
                } else {
                    forbiddenRequests += 1
                    status = 401
                    body = "{}"
                }
                if status == 200 { successful += 1 }
            }
            return (
                Data(body.utf8),
                HTTPURLResponse(
                    url: request.url!, statusCode: status,
                    httpVersion: nil, headerFields: nil)!
            )
        }
    }

    struct Fixture: Sendable {
        let root: URL
        let clock = Clock()
        let keychain: Keychain
        var live: URL { root.appendingPathComponent("live.json") }
        var profile: URL { root.appendingPathComponent("profile.json") }
        var snapshots: URL { root.appendingPathComponent("snapshots", isDirectory: true) }
        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("fixture-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            keychain = Keychain(root.appendingPathComponent("keychain.json"))
        }
        func auth(_ owner: String = "a", generation: Int = 1, renewable: Bool = true) -> ClaudeAuth
        {
            ClaudeAuth(
                oauth: .init(
                    accessToken: "review-access-\(owner)-\(generation)",
                    refreshToken: renewable ? "review-refresh-\(owner)-\(generation)" : nil,
                    expiresAt: 4_102_444_800_000),
                accountIdentity: ClaudeAccountIdentity(accountUUID: "review-\(owner)"))
        }
        func publish(_ auth: ClaudeAuth, recordIdentity: Bool = true) throws {
            var liveAuth = auth
            liveAuth.accountIdentity = nil
            liveAuth.previousCredentialFingerprint = nil
            let data = try JSONEncoder().encode(liveAuth)
            try SecureFileWriter.write(data, to: keychain.url)
            try SecureFileWriter.write(data, to: live)
            struct Profile: Encodable { let oauthAccount: ClaudeAccountIdentity? }
            try SecureFileWriter.write(
                JSONEncoder().encode(
                    Profile(
                        oauthAccount: recordIdentity ? auth.accountIdentity : nil)), to: profile)
        }
        func store() -> ClaudeCredentialStore {
            ClaudeCredentialStore(
                snapshotsDir: snapshots, fileURL: live,
                readKeychain: keychain.read, saveKeychain: keychain.save,
                profiles: ClaudeProfileStore(fileURL: profile))
        }
        @MainActor func manager(_ server: Server) -> AccountsManager {
            let store = store()
            let clock = clock
            let coordinator = ClaudeUsageCoordinator(operation: { account in
                return try await UsageService.fetchClaude(
                    account, store: store, now: clock.now,
                    transport: server.send)
            })
            return AccountsManager(
                persistenceURL: root.appendingPathComponent("accounts.json"),
                claudeStore: store,
                codexStore: CodexCredentialStore(
                    authURL: root.appendingPathComponent("codex-live.json"),
                    snapshotsDir: root.appendingPathComponent("codex-snapshots")),
                geminiStore: GeminiCredentialStore(
                    authURL: root.appendingPathComponent("gemini-live.json"),
                    accountsFileURL: root.appendingPathComponent("gemini-accounts.json"),
                    snapshotsDir: root.appendingPathComponent("gemini-snapshots")),
                antigravityStore: AntigravityUsageStore(
                    usageFileURL: root.appendingPathComponent("agy.json"),
                    settingsURL: root.appendingPathComponent("agy-settings.json"),
                    hookScriptURL: root.appendingPathComponent("agy-hook.sh")),
                fetchUsage: { try await coordinator.fetch(for: $0) })
        }
        func saved(_ account: Account) throws -> ClaudeAuth {
            try JSONDecoder().decode(
                ClaudeAuth.self,
                from: Data(
                    contentsOf:
                        snapshots.appendingPathComponent(account.credentialSnapshot!)))
        }
        func cleanup() { try? FileManager.default.removeItem(at: root) }
    }

    func usage(_ manager: AccountsManager, _ account: Account) throws -> Usage {
        try XCTUnwrap(manager.accounts.first(where: { $0.id == account.id })?.usage)
    }

    /// Holds both allowed requests so explicit current-login imports can finish between responses.
    actor TerminalRaceServer {
        private var rejecting = false
        private var phase = 0
        private var getCount = 0
        private var latestCount = 0
        private var postCount = 0
        private var gate: CheckedContinuation<Void, Never>?
        func beginRejections() { rejecting = true }
        func currentPhase() -> Int { phase }
        func counts() -> (get: Int, latest: Int, post: Int) { (getCount, latestCount, postCount) }
        func release() {
            gate?.resume()
            gate = nil
        }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            if request.httpMethod == "POST" { postCount += 1 }
            getCount += 1
            let status: Int
            let body: String
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer review-access-a-3" {
                latestCount += 1
                status = 200
                body = #"{"five_hour":{"utilization":90}}"#
            } else if rejecting {
                phase += 1
                if phase <= 2 { await withCheckedContinuation { gate = $0 } }
                status = 401
                body = "{}"
            } else {
                status = 200
                body = #"{"five_hour":{"utilization":20}}"#
            }
            return (
                Data(body.utf8),
                HTTPURLResponse(
                    url: request.url!, statusCode: status,
                    httpVersion: nil, headerFields: nil)!
            )
        }
    }

    /// Exercise the same manager/store injection as other tests with a held terminal response.
    func raceManager(_ f: Fixture, server: TerminalRaceServer) -> AccountsManager {
        let store = f.store()
        let clock = f.clock
        let coordinator = ClaudeUsageCoordinator(operation: { account in
            try await UsageService.fetchClaude(
                account, store: store, now: clock.now, transport: server.send)
        })
        return AccountsManager(
            persistenceURL: f.root.appendingPathComponent("accounts.json"),
            claudeStore: store,
            codexStore: CodexCredentialStore(
                authURL: f.root.appendingPathComponent("codex-live.json"),
                snapshotsDir: f.root.appendingPathComponent("codex-snapshots")),
            geminiStore: GeminiCredentialStore(
                authURL: f.root.appendingPathComponent("gemini-live.json"),
                accountsFileURL: f.root.appendingPathComponent("gemini-accounts.json"),
                snapshotsDir: f.root.appendingPathComponent("gemini-snapshots")),
            antigravityStore: AntigravityUsageStore(
                usageFileURL: f.root.appendingPathComponent("agy.json"),
                settingsURL: f.root.appendingPathComponent("agy-settings.json"),
                hookScriptURL: f.root.appendingPathComponent("agy-hook.sh")),
            fetchUsage: { try await coordinator.fetch(for: $0) })
    }

    func waitForPhase(_ expected: Int, server: TerminalRaceServer) async throws {
        for _ in 0..<400 {
            if await server.currentPhase() == expected { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Synthetic request did not reach controlled response boundary")
        throw CancellationError()
    }

    /// A completed import must not be latched by an older generation's delayed terminal response.
    func terminalRace(importBeforeFinal401: Bool) async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        try f.publish(f.auth(renewable: false))
        let server = TerminalRaceServer()
        let manager = raceManager(f, server: server)
        await manager.discoverLiveAccounts()
        let account = try XCTUnwrap(manager.accounts.first)
        await manager.refreshAll()
        let cached = try usage(manager, account)
        await server.beginRejections()
        let operation = Task { @MainActor in await manager.refreshAll() }
        try await waitForPhase(1, server: server)
        try f.publish(f.auth(generation: 2, renewable: false))
        await server.release()
        try await waitForPhase(2, server: server)
        try f.publish(f.auth(generation: 3))
        if importBeforeFinal401 {
            _ = await manager.importCurrentAccount(provider: .claude)
        }
        await server.release()
        await operation.value
        XCTAssertTrue(
            try f.saved(account).accessToken
                == f.auth(generation: importBeforeFinal401 ? 3 : 2).accessToken)
        let before = await server.counts()
        XCTAssertEqual(before.get, 3, "The operation must stop after its one new-generation retry")
        XCTAssertEqual(before.post, 0)
        if importBeforeFinal401 {
            XCTAssertNil(
                manager.refreshError(for: account),
                "A stale terminal result must not label the imported login as rejected")
        }
        f.clock.advance(100)
        await manager.refreshAll()
        await manager.refreshAll(retryingRejectedLogins: true)
        let after = await server.counts()
        let updated = try usage(manager, account)
        XCTAssertEqual(after.post, 0)
        XCTAssertGreaterThan(
            after.latest, 0, "An old terminal response locked a newly imported untested generation")
        XCTAssertEqual(updated.fiveHour.usedFraction, 0.9)
        XCTAssertNotEqual(updated.fetchedAt, cached.fetchedAt)
        XCTAssertNil(manager.refreshError(for: account))
        XCTAssertEqual(f.keychain.writeCount(), 0)
    }

    func testNewImportDuringLast401CannotBeLockedByOlderGeneration() async throws {
        try await terminalRace(importBeforeFinal401: true)
    }

    /// Single-variable control: identical live publication, but no explicit import before the delayed response.
    func testNewLiveDuringLast401WithoutImportRecovers() async throws {
        try await terminalRace(importBeforeFinal401: false)
    }

    /// The terminal rejection belongs to g2 (the actual last retry), so unchanged g2 remains held.
    func testLastRetryGenerationStaysHeldWithoutReplacement() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        try f.publish(f.auth(renewable: false))
        let server = TerminalRaceServer()
        let manager = raceManager(f, server: server)
        await manager.discoverLiveAccounts()
        let account = try XCTUnwrap(manager.accounts.first)
        await manager.refreshAll()
        let cached = try usage(manager, account)
        await server.beginRejections()
        let operation = Task { @MainActor in await manager.refreshAll() }
        try await waitForPhase(1, server: server)
        try f.publish(f.auth(generation: 2, renewable: false))
        await server.release()
        try await waitForPhase(2, server: server)
        await server.release()
        await operation.value
        await manager.refreshAll()
        await manager.refreshAll(retryingRejectedLogins: true)
        let counts = await server.counts()
        XCTAssertEqual(counts.get, 3, "The g2 rejection must hold g2, not the initial g1")
        XCTAssertEqual(counts.post, 0)
        XCTAssertEqual(try usage(manager, account), cached)
        XCTAssertNotNil(manager.refreshError(for: account))
        XCTAssertEqual(f.keychain.writeCount(), 0)
    }

    /// Locked A and missing A snapshots cannot use B or an unidentified live generation as their credential.
    func testTerminalAndMissingSnapshotNeverBorrowUnrelatedLive() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        try f.publish(f.auth(renewable: false))
        let server = Server()
        let manager = f.manager(server)
        await manager.discoverLiveAccounts()
        let accountA = try XCTUnwrap(manager.accounts.first)
        let accountB = try await manager.importCredentialData(
            provider: .claude,
            data: JSONEncoder().encode(f.auth("b"))
        ).account
        await manager.refreshAll()
        let cachedA = try usage(manager, accountA)
        await server.expireA()
        f.clock.advance(90)
        await manager.refreshAll()
        XCTAssertEqual(
            manager.refreshError(for: accountA), ClaudeAuthError.loginRequired.displayMessage)
        let locked = await server.counts()
        try f.publish(f.auth("b"))
        await manager.refreshAll()
        await manager.refreshAll(retryingRejectedLogins: true)
        let unrelated = await server.counts()
        XCTAssertEqual(unrelated.a, locked.a)
        XCTAssertEqual(unrelated.b, locked.b + 2)
        XCTAssertEqual(try usage(manager, accountA), cachedA)
        XCTAssertTrue(try f.saved(accountA).accessToken == f.auth().accessToken)
        XCTAssertEqual(try usage(manager, accountB).fiveHour.usedFraction, 0.45)
        XCTAssertNil(manager.refreshError(for: accountB))
        try f.publish(f.auth("unknown"), recordIdentity: false)
        await manager.refreshAll()
        let unknown = await server.counts()
        XCTAssertEqual(unknown.a, unrelated.a)
        XCTAssertEqual(unknown.forbidden, 0)
        try FileManager.default.removeItem(
            at: f.snapshots.appendingPathComponent(accountA.credentialSnapshot!))
        await manager.refreshAll()
        let missing = await server.counts()
        XCTAssertEqual(missing.a, unknown.a)
        XCTAssertEqual(missing.forbidden, 0)
        XCTAssertEqual(
            manager.refreshError(for: accountA), ClaudeAuthError.missingCredentials.displayMessage)
        XCTAssertEqual(try usage(manager, accountA), cachedA)
        XCTAssertEqual(manager.accounts.count, 2)
        XCTAssertEqual(missing.post, 0)
        XCTAssertEqual(f.keychain.writeCount(), 0)
    }
}
