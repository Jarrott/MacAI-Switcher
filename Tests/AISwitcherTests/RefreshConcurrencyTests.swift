import Foundation
import XCTest

@testable import AISwitcher

/// Usage refresh fan-out is bounded per provider without skipping accounts or making
/// providers wait on each other. Synthetic accounts and an injected transport only.
@MainActor
final class RefreshConcurrencyTests: XCTestCase {
    private actor Tracker {
        private var inFlight: [Provider: Int] = [:]
        private(set) var peak: [Provider: Int] = [:]
        private(set) var peakTotal = 0
        private(set) var reads: [UUID] = []

        func begin(_ account: Account) {
            reads.append(account.id)
            let current = inFlight[account.provider, default: 0] + 1
            inFlight[account.provider] = current
            peak[account.provider] = max(peak[account.provider, default: 0], current)
            peakTotal = max(peakTotal, inFlight.values.reduce(0, +))
        }

        func end(_ account: Account) { inFlight[account.provider, default: 0] -= 1 }
    }

    private struct Snapshot: Encodable { let accounts: [Account] }

    /// Five Claude and three Codex accounts: each provider peaks at the limit, both providers
    /// run side by side, and every account is still read exactly once per refresh.
    func testRefreshCapsConcurrentReadsPerProviderAndReadsEveryAccount() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let claude = (0..<5).map {
            Account(
                provider: .claude, label: "Claude \($0)", plan: .pro,
                accountID: "synthetic-claude-\($0)", credentialSnapshot: nil)
        }
        let codex = (0..<3).map {
            Account(
                provider: .codex, label: "Codex \($0)", plan: .plus,
                accountID: "synthetic-codex-\($0)", credentialSnapshot: nil)
        }
        let url = directory.appendingPathComponent("accounts.json")
        try JSONEncoder().encode(Snapshot(accounts: claude + codex)).write(to: url)

        let tracker = Tracker()
        let manager = isolatedAccountsManager(at: directory, persistenceURL: url) { account in
            await tracker.begin(account)
            try await Task.sleep(for: .milliseconds(50))
            await tracker.end(account)
            var usage = Usage.empty
            usage.fiveHour = UsageWindow(usedFraction: 0.5, resetsAt: nil)
            return usage
        }
        manager.loadForPreview()
        XCTAssertEqual(manager.accounts.count, 8)

        await manager.refreshAll()

        let limit = AccountsManager.maxConcurrentUsageRequestsPerProvider
        let peak = await tracker.peak
        XCTAssertEqual(peak[.claude], limit, "Claude reads must never exceed the per-provider cap")
        XCTAssertEqual(peak[.codex], limit)
        let peakTotal = await tracker.peakTotal
        XCTAssertEqual(peakTotal, 2 * limit, "Providers must not serialize each other")
        let reads = await tracker.reads
        XCTAssertEqual(reads.count, 8, "Every account is read exactly once")
        XCTAssertEqual(Set(reads), Set((claude + codex).map(\.id)))
        XCTAssertTrue(manager.accounts.allSatisfy { $0.usage.fiveHour.usedFraction == 0.5 })
        XCTAssertFalse(manager.isRefreshing)
    }
}
