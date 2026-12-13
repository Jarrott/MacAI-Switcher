import Foundation
import XCTest

@testable import AISwitcher

/// Pure presentation/command tests are separate from native geometry and physical input coverage.
@MainActor
final class MenuBrowserStateTests: XCTestCase {
    actor Counter {
        var value = 0
        func increment() { value += 1 }
    }

    func testBrowsingDoesNotWriteRefreshOrChangeActiveSlots() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fetches = Counter()
        let manager = try await multiAccountFixture(at: directory, count: 30) { account in
            await fetches.increment()
            return account.usage
        }
        let initialFetches = await fetches.value
        let state = MenuAccountBrowserState()
        let initial = manager.accounts
        let active = manager.activeAccountIDs
        let disk = try tree(directory)
        let sample = manager.currentAntigravityUsage.report
        for provider in [Provider?.none, .codex, .claude, .gemini] {
            state.provider = provider
            for query in ["", " Workspace ", "sample3", "未匹配", "no match"] {
                state.query = query
                state.projectionChanged(accounts: manager.accounts)
                state.changeLayout()
                state.selectLayout(.grid)
                let projected = state.filtered(manager.orderedAccounts)
                XCTAssertEqual(
                    projected.map(\.id),
                    manager.orderedAccounts.filter { projected.map(\.id).contains($0.id) }.map(\.id)
                )
                if let id = projected.last?.id {
                    state.toggleDetails(id)
                    state.toggleDetails(id)
                }
            }
        }
        state.locateCLI()
        XCTAssertEqual(state.scrollRequest?.target, .currentCLI)
        for provider in manager.visibleProviders { state.locateCurrent(provider, manager: manager) }
        XCTAssertEqual(manager.accounts.map(\.id), initial.map(\.id))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(try encoder.encode(manager.accounts), try encoder.encode(initial))
        XCTAssertEqual(manager.activeAccountIDs, active)
        let finalFetches = await fetches.value
        XCTAssertEqual(finalFetches - initialFetches, 0, "Browsing issues zero quota commands")
        XCTAssertEqual(try tree(directory), disk, "Browsing has zero file writes")
        XCTAssertEqual(manager.currentAntigravityUsage.report?.sampledAt, sample?.sampledAt)
        XCTAssertEqual(manager.currentAntigravityUsage.report?.quotas, sample?.quotas)
        XCTAssertFalse(manager.isRefreshing)
        XCTAssertTrue(state.pending.isEmpty)
    }

    func testUUIDSurvivesRenameReorderAndRefreshButDeletionClearsDetails() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = try await multiAccountFixture(
            at: directory, count: 12, only: .codex, cli: false)
        let state = MenuAccountBrowserState()
        let target = try XCTUnwrap(manager.accounts.last)
        state.toggleDetails(target.id)
        let refresh = Task { await manager.refreshAll() }
        manager.moveAccount(target.id, toIndexInProvider: 0)
        XCTAssertTrue(manager.rename(target, to: "Changed label"))
        await refresh.value
        state.reconcile(accounts: manager.accounts)
        XCTAssertEqual(state.expandedAccountID, target.id)
        XCTAssertEqual(manager.accounts.first?.id, target.id)
        XCTAssertEqual(manager.accounts.first?.displayLabel, "Changed label")
        XCTAssertTrue(manager.remove(target))
        state.reconcile(accounts: manager.accounts)
        XCTAssertNil(state.expandedAccountID)
    }

    func testExplicitSwitchUsesRealSuccessAndFailureWithPendingGuard() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let counter = Counter()
        let manager = isolatedAccountsManager(
            at: directory, ephemeral: false,
            fetchUsage: { _ in
                await counter.increment()
                return .empty
            })
        func credential(_ id: String) throws -> Data {
            try JSONEncoder().encode(
                CodexAuth(
                    tokens: .init(
                        accessToken: "synthetic-\(id)", refreshToken: "synthetic-refresh",
                        accountID: id)))
        }
        let first = try await manager.importCredentialData(
            provider: .codex, data: credential("one")
        ).account
        let second = try await manager.importCredentialData(
            provider: .codex, data: credential("two")
        ).account
        await manager.activate(first)
        let state = MenuAccountBrowserState()
        var calls = 0
        let switching = Task {
            await state.switchAccount(id: second.id, manager: manager) { account in
                calls += 1
                try? await Task.sleep(for: .milliseconds(40))
                await manager.activate(account)
            }
        }
        try await Task.sleep(for: .milliseconds(10))
        XCTAssertEqual(state.pending[.codex], second.id)
        XCTAssertTrue(manager.isActive(first), "No optimistic checkmark")
        state.query = "search before reopening"
        state.provider = .claude
        state.toggleDetails(first.id)
        state.changeLayout()
        XCTAssertEqual(state.pending[.codex], second.id)
        state.resetPresentation()
        XCTAssertEqual(state.query, "")
        XCTAssertNil(state.provider)
        XCTAssertNil(state.expandedAccountID)
        XCTAssertEqual(
            state.pending[.codex], second.id, "Reopening keeps the pending command guard")
        await state.switchAccount(id: second.id, manager: manager) { _ in calls += 1 }
        await switching.value
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(manager.isActive(second))
        XCTAssertNil(state.switchErrors[second.id])
        XCTAssertTrue(state.pending.isEmpty)
        // Corrupt only the isolated synthetic snapshot to exercise the real failure path.
        let snapshot = try XCTUnwrap(first.credentialSnapshot)
        try FileManager.default.removeItem(
            at: directory.appendingPathComponent("isolated-codex").appendingPathComponent(snapshot))
        await state.switchAccount(id: first.id, manager: manager)
        XCTAssertTrue(manager.isActive(second))
        XCTAssertNotNil(state.switchErrors[first.id])
        state.query = "hide the failed row"
        state.provider = .gemini
        state.locateAccount(first.id, manager: manager)
        XCTAssertEqual(state.provider, .codex)
        XCTAssertEqual(state.query, "")
        XCTAssertEqual(state.scrollRequest?.target, .account(first.id))
        XCTAssertTrue(manager.isActive(second))
        let fetches = await counter.value
        XCTAssertEqual(fetches, 0, "Switching does not add a quota refresh")
    }

    func testReadOnlyGoogleAndRemovedPendingTargetsCannotActivate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = try await multiAccountFixture(at: directory, count: 4, only: .gemini)
        let state = MenuAccountBrowserState()
        let readonly = try XCTUnwrap(
            manager.accounts.first { AntigravityUsageStore.isAntigravityAccountID($0.accountID) })
        var calls = 0
        await state.switchAccount(id: readonly.id, manager: manager) { _ in calls += 1 }
        XCTAssertEqual(calls, 0)
        let target = try XCTUnwrap(manager.accounts.last)
        state.toggleDetails(target.id)
        await state.switchAccount(id: target.id, manager: manager) { account in
            XCTAssertTrue(manager.remove(account))
            state.reconcile(accounts: manager.accounts)
        }
        XCTAssertNil(state.expandedAccountID)
        XCTAssertNil(state.switchErrors[target.id])
        XCTAssertTrue(state.pending.isEmpty)
    }

    private func tree(_ root: URL) throws -> [String: Data] {
        let urls = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey])!
        var result: [String: Data] = [:]
        for case let url as URL in urls
        where (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
            result[url.path] = try Data(contentsOf: url)
        }
        return result
    }
}
