import Foundation
import XCTest

@testable import AISwitcher

/// Real menu/discovery/import/refresh ordering with all providers isolated by the shared test helper.
@MainActor
final class AntigravityEntryPointTests: XCTestCase {
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var store: AntigravityUsageStore {
            AntigravityUsageStore(
                usageFileURL: root.appendingPathComponent("usage.json"),
                settingsURL: root.appendingPathComponent("settings.json"),
                hookScriptURL: root.appendingPathComponent("hook.py"))
        }
        func save(_ snapshots: [AntigravityUsageSnapshot]) throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            try encoder.encode(
                AntigravityUsageFile(
                    activeEmail: nil,
                    accounts: Dictionary(uniqueKeysWithValues: snapshots.map { ($0.email, $0) }))
            )
            .write(to: store.usageFileURL)
        }
        func clean() { try? FileManager.default.removeItem(at: root) }
    }
    private func sample(
        _ time: Date, _ value: Double = 0.12, email: String = "a@example.invalid", version: Int? = 2
    ) -> AntigravityUsageSnapshot {
        .init(
            email: email, quota: ["gemini-5h": .init(remainingFraction: value)], recordedAt: time,
            recordingVersion: version)
    }

    func testAllDiscoveryEntrypointsRejectInvalidUpdatesAndKeepErrors() async throws {
        for entry in ["menu", "startup", "import", "automatic", "manual"] {
            for invalid in ["future", "stale", "legacy", "empty"] {
                let fixture = Fixture()
                defer { fixture.clean() }
                let now = Date().addingTimeInterval(-1)
                try fixture.save([sample(now.addingTimeInterval(-172800))])
                let manager = isolatedAccountsManager(
                    at: fixture.root, antigravityStore: fixture.store)
                manager.syncAntigravityAccounts()
                await manager.refreshAll()
                let old = try XCTUnwrap(manager.accounts.first)
                XCTAssertNotNil(manager.refreshError(for: old))
                var next = sample(
                    invalid == "future"
                        ? now.addingTimeInterval(3600)
                        : invalid == "stale" ? now.addingTimeInterval(-901) : now,
                    0.88, version: invalid == "legacy" ? 1 : 2)
                if invalid == "empty" { next.quota = [:] }
                try fixture.save([next])
                switch entry {
                case "menu": manager.syncAntigravityAccounts()
                case "startup": await manager.discoverLiveAccounts()
                case "import": _ = await manager.importCurrentAccount(provider: .gemini)
                default: await manager.refreshAll(retryingRejectedLogins: entry == "manual")
                }
                XCTAssertEqual(manager.accounts.first?.usage, old.usage, "\(entry) / \(invalid)")
                XCTAssertNotNil(manager.refreshError(for: old))
            }
        }
    }

    func testFuturePoisonedCacheRecoversAndMenuAcknowledgementSurvivesRefresh() async throws {
        let fixture = Fixture()
        defer { fixture.clean() }
        // Exact wire-representable time keeps strict equality meaningful after JSON round trips.
        let now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 1)
        try fixture.save([
            sample(now.addingTimeInterval(3600), 0.88),
            sample(now.addingTimeInterval(-172800), email: "b@example.invalid"),
        ])
        let manager = isolatedAccountsManager(at: fixture.root, antigravityStore: fixture.store)
        manager.syncAntigravityAccounts()
        await manager.refreshAll()
        let a = try XCTUnwrap(manager.accounts.first { $0.email == "a@example.invalid" })
        let b = try XCTUnwrap(manager.accounts.first { $0.email == "b@example.invalid" })
        XCTAssertTrue(a.usage.isGoogleUsageStale())
        XCTAssertNotNil(manager.refreshError(for: a))
        try fixture.save([
            sample(now, 0.43), sample(now.addingTimeInterval(-172800), email: "b@example.invalid"),
        ])
        manager.syncAntigravityAccounts()
        XCTAssertNil(manager.refreshError(for: a))
        for manual in [true, false, true] {
            await manager.refreshAll(retryingRejectedLogins: manual)
            let actual = try XCTUnwrap(manager.accounts.first { $0.id == a.id })
            XCTAssertEqual(actual.usage.fetchedAt, now)
            XCTAssertEqual(actual.usage.fiveHour.remainingFraction!, 0.43, accuracy: 0.00001)
            XCTAssertNil(manager.refreshError(for: actual))
            XCTAssertEqual(manager.accounts.first { $0.id == b.id }?.usage, b.usage)
            XCTAssertNotNil(manager.refreshError(for: b))
        }
    }

    func testIdentityMismatchAndUnacknowledgedEqualCacheCannotRecover() {
        let now = Date()
        let snapshot = sample(now, 0.43)
        var account = Account(
            provider: .gemini, label: "synthetic", email: "b@example.invalid", plan: .pro,
            accountID: AntigravityUsageStore.accountID(forEmail: "a@example.invalid"))
        XCTAssertNil(AntigravitySamplePolicy.trustedUsage(snapshot, for: account, now: now))
        account.email = snapshot.email
        account.usage = AntigravityUsageParser.parseSnapshot(snapshot)
        var state = AntigravityAccountState()
        XCTAssertFalse(state.accept(account.usage, for: &account, now: now))
        XCTAssertNil(state.acknowledgement(for: account, now: now))
    }

    private actor Gate {
        var started = false
        var continuation: CheckedContinuation<Void, Never>?
        func wait() async {
            started = true
            await withCheckedContinuation { continuation = $0 }
        }
        func release() {
            continuation?.resume()
            continuation = nil
        }
    }

    func testRemovedAccountLateSuccessAndFailureDoNotAffectHealthyAccounts() async throws {
        for fails in [false, true] {
            let fixture = Fixture()
            defer { fixture.clean() }
            let gate = Gate()
            let manager = isolatedAccountsManager(
                at: fixture.root,
                fetchUsage: { account in
                    if account.accountID == "mock-2" {
                        await gate.wait()
                        if fails { throw GoogleUsageError.commandFailed }
                    }
                    return account.usage
                })
            manager.installMockData()
            let removed = try XCTUnwrap(manager.accounts.first { $0.accountID == "mock-2" })
            let healthy = manager.accounts.filter { $0.id != removed.id }.map(\.usage)
            let refresh = Task { await manager.refreshAll() }
            while !(await gate.started) { await Task.yield() }
            XCTAssertTrue(manager.remove(removed))
            await gate.release()
            await refresh.value
            XCTAssertEqual(manager.accounts.count, 3)
            XCTAssertEqual(manager.accounts.map(\.usage), healthy)
            XCTAssertTrue(manager.refreshErrors.isEmpty)
            XCTAssertNil(manager.lastError)
        }
    }
}
