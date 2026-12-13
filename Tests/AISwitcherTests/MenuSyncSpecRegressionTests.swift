import Foundation
import XCTest

@testable import AISwitcher

// Copy into a disposable r2 test target alongside its original IsolatedAccountsManager.swift.
private let evidenceRoot = FileManager.default.temporaryDirectory

private struct ReviewFixture {
    let root: URL
    let store: AntigravityUsageStore
    init() throws {
        root = evidenceRoot.appendingPathComponent("fixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = AntigravityUsageStore(
            usageFileURL: root.appendingPathComponent("usage.json"),
            settingsURL: root.appendingPathComponent("settings.json"),
            hookScriptURL: root.appendingPathComponent("hook.py"))
    }
    func clear() { try? FileManager.default.removeItem(at: root) }
    func save(_ snapshots: [AntigravityUsageSnapshot], active: String? = "a@example.invalid") throws
    {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(
            AntigravityUsageFile(
                activeEmail: active,
                accounts: Dictionary(uniqueKeysWithValues: snapshots.map { ($0.email, $0) }))
        )
        .write(to: store.usageFileURL)
    }
}

private func reviewSnapshot(
    _ at: Date, remaining: Double = 0.12,
    email: String = "a@example.invalid", version: Int? = 2
) -> AntigravityUsageSnapshot {
    .init(
        email: email, quota: ["gemini-5h": .init(remainingFraction: remaining)],
        recordedAt: at, recordingVersion: version)
}

@MainActor
final class ReviewBlockingSpecTests: XCTestCase {
    /// MenuContentView.onAppear uses this sync entry, not the validated coordinator fetch.
    func testMenuSyncMustNotOverwriteWithFutureStaleOrLegacyEvent() async throws {
        for kind in ["future", "stale", "legacy"] {
            let fixture = try ReviewFixture()
            defer { fixture.clear() }
            let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
            try fixture.save([reviewSnapshot(now.addingTimeInterval(-172800))])
            let manager = isolatedAccountsManager(at: fixture.root, antigravityStore: fixture.store)
            manager.syncAntigravityAccounts()
            let original = try XCTUnwrap(manager.accounts.first)
            let incoming = reviewSnapshot(
                kind == "future"
                    ? now.addingTimeInterval(3600)
                    : kind == "stale" ? now.addingTimeInterval(-901) : now,
                remaining: 0.88, version: kind == "legacy" ? 1 : 2)
            try fixture.save([incoming])
            manager.syncAntigravityAccounts()
            XCTAssertEqual(
                manager.accounts.first?.usage.fetchedAt, original.usage.fetchedAt,
                "\(kind) must not overwrite saved time")
            XCTAssertEqual(
                manager.accounts.first?.usage.fiveHour.remainingFraction,
                original.usage.fiveHour.remainingFraction, "\(kind) must not overwrite saved value")
        }
    }

    func testMenuSyncMustNotConsumeFreshEventAndPreventClearingError() async throws {
        let fixture = try ReviewFixture()
        defer { fixture.clear() }
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        try fixture.save([reviewSnapshot(now.addingTimeInterval(-172800))])
        let coordinator = AntigravityUsageCoordinator(query: {
            throw GoogleUsageError.identityUnconfirmed
        })
        let manager = isolatedAccountsManager(
            at: fixture.root, antigravityStore: fixture.store, antigravityCoordinator: coordinator)
        manager.syncAntigravityAccounts()
        await manager.refreshAll()
        let account = try XCTUnwrap(manager.accounts.first)
        XCTAssertNotNil(manager.refreshError(for: account))
        try fixture.save([reviewSnapshot(now, remaining: 0.43)])
        manager.syncAntigravityAccounts()
        await manager.refreshAll(retryingRejectedLogins: true)
        XCTAssertEqual(manager.accounts.first?.usage.fetchedAt, now)
        XCTAssertEqual(
            manager.accounts.first!.usage.fiveHour.remainingFraction!, 0.43, accuracy: 0.000001)
        XCTAssertNil(
            manager.refreshError(for: account),
            "A fresh trusted hook event must recover the card and clear its error even when the menu opens first"
        )
    }
}
