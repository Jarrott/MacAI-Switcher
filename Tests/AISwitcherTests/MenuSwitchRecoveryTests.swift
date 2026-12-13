import AppKit
import Foundation
import XCTest

@testable import AISwitcher

/// Recover menu failures through real isolated credential stores and the existing Settings command.
/// Hidden native hosts test observation/lifecycle only, never physical input or real provider data.
@MainActor
final class MenuSwitchRecoveryTests: XCTestCase {
    @MainActor private final class Gate {
        var continuation: CheckedContinuation<Void, Never>?
        func wait() async { await withCheckedContinuation { continuation = $0 } }
        func release() {
            continuation?.resume()
            continuation = nil
        }
    }

    private struct RemovedSnapshot {
        let path: URL
        let bytes: Data
        func restore() throws { try SecureFileWriter.write(bytes, to: path) }
    }

    /// Each fixture owns all credential/persistence paths; errors are created only by real activation.
    @MainActor private struct Fixture {
        let directory: URL
        let manager: AccountsManager
        let state = MenuAccountBrowserState()
        let first: Account
        let target: Account
        let other: Account
        let google: Account
        let googleTarget: Account
        let removed: RemovedSnapshot

        init() async throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString)
            manager = isolatedAccountsManager(at: directory, ephemeral: false)
            first = try await MenuSwitchRecoveryTests.add("first", to: manager)
            target = try await MenuSwitchRecoveryTests.add("recover-target", to: manager)
            other = try await MenuSwitchRecoveryTests.add("other-failure", to: manager)
            google = try await MenuSwitchRecoveryTests.add(
                "google-active", provider: .gemini, to: manager)
            googleTarget = try await MenuSwitchRecoveryTests.add(
                "google-failure", provider: .gemini, to: manager)
            await manager.activate(first)
            await manager.activate(google)
            removed = try MenuSwitchRecoveryTests.removeSnapshot(target, at: directory)
            _ = try MenuSwitchRecoveryTests.removeSnapshot(other, at: directory)
            _ = try MenuSwitchRecoveryTests.removeSnapshot(googleTarget, at: directory)
            for account in [target, other, googleTarget] {
                await state.switchAccount(id: account.id, manager: manager)
                XCTAssertNotNil(state.switchErrors[account.id])
            }
        }
        func close() { try? FileManager.default.removeItem(at: directory) }
        func reconcile() {
            state.reconcile(accounts: manager.accounts, activeAccountIDs: manager.activeAccountIDs)
        }
        func assertOtherFailures(file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertNotNil(state.switchErrors[other.id], file: file, line: line)
            XCTAssertNotNil(state.switchErrors[googleTarget.id], file: file, line: line)
        }
    }

    /// Keep the menu mounted while Settings activates B; only actual active changes resolve B's error.
    func testMountedMenuObservesExternalRecoveryAndPreservesOtherFailures() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.finishLaunching()
        let loc = LocalizationManager.shared
        let old = loc.language
        defer { loc.language = old }
        for language in [AppLanguage.english, .chinese] {
            loc.language = language
            let fixture = try await Fixture()
            defer { fixture.close() }
            let host = MenuNativeTestHost(manager: fixture.manager, browser: fixture.state)
            defer { host.close() }
            try await host.settle()
            try host.capture("recovery-before")
            await fixture.manager.activate(fixture.target)
            try await host.settle()
            XCTAssertTrue(fixture.manager.isActive(fixture.first))
            XCTAssertNotNil(
                fixture.state.switchErrors[fixture.target.id],
                "Another failed command cannot clear the menu error")
            try fixture.removed.restore()
            await fixture.manager.activate(fixture.target)
            XCTAssertTrue(fixture.manager.isActive(fixture.target))
            XCTAssertNil(fixture.manager.lastError)
            // Do not call reconcile or switchAccount here: verify MenuContentView's real observation.
            try await host.settle()
            XCTAssertNil(fixture.state.switchErrors[fixture.target.id])
            fixture.assertOtherFailures()
            try host.capture("recovery-after-with-other-failures")
        }
    }

    /// A new presentation reconciles recovery that occurred while no menu view was mounted.
    func testReopeningReconcilesActualRecoveryWithoutClearingUnresolvedErrors() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        do {
            let original = MenuNativeTestHost(manager: fixture.manager, browser: fixture.state)
            try await original.settle()
            original.close()
        }
        try fixture.removed.restore()
        await fixture.manager.activate(fixture.target)
        fixture.state.resetPresentation()
        XCTAssertNotNil(
            fixture.state.switchErrors[fixture.target.id],
            "No mounted view has reconciled recovery yet")
        let reopened = MenuNativeTestHost(manager: fixture.manager, browser: fixture.state)
        defer { reopened.close() }
        try await reopened.settle()
        XCTAssertTrue(fixture.manager.isActive(fixture.target))
        XCTAssertNil(fixture.state.switchErrors[fixture.target.id])
        fixture.assertOtherFailures()
    }

    /// An explicit already-active retry is idempotent: it resolves just that error and issues no command.
    func testAlreadyActiveRetryClearsOnlyRecoveredUUIDWithoutInvokingAction() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        try fixture.removed.restore()
        await fixture.manager.activate(fixture.target)
        let before = try fileBytes(at: fixture.directory)
        var commands = 0
        await fixture.state.switchAccount(id: fixture.target.id, manager: fixture.manager) { _ in
            commands += 1
        }
        XCTAssertEqual(commands, 0)
        XCTAssertEqual(try fileBytes(at: fixture.directory), before)
        XCTAssertNil(fixture.state.switchErrors[fixture.target.id])
        fixture.assertOtherFailures()
    }

    /// Recover B while different Codex/Google UUIDs are pending; neither provider guard is released early.
    func testRecoveryDuringPendingCommandsKeepsGuardsAndUUIDScopedFailures() async throws {
        let fixture = try await Fixture()
        defer { fixture.close() }
        let codexPending = try await Self.add("codex-pending", to: fixture.manager)
        let googlePending = try await Self.add(
            "google-pending", provider: .gemini, to: fixture.manager)
        _ = try Self.removeSnapshot(codexPending, at: fixture.directory)
        let codexGate = Gate()
        let googleGate = Gate()
        var commands = 0
        let codexTask = Task {
            await fixture.state.switchAccount(id: codexPending.id, manager: fixture.manager) {
                account in
                commands += 1
                await codexGate.wait()
                await fixture.manager.activate(account)
            }
        }
        let googleTask = Task {
            await fixture.state.switchAccount(id: googlePending.id, manager: fixture.manager) {
                account in
                commands += 1
                await googleGate.wait()
                await fixture.manager.activate(account)
            }
        }
        for _ in 0..<100 where codexGate.continuation == nil || googleGate.continuation == nil {
            await Task.yield()
        }
        XCTAssertNotNil(codexGate.continuation)
        XCTAssertNotNil(googleGate.continuation)
        defer {
            codexGate.release()
            googleGate.release()
        }
        let expectedPending: [Provider: UUID] = [
            .codex: codexPending.id, .gemini: googlePending.id,
        ]
        try fixture.removed.restore()
        await fixture.manager.activate(fixture.target)
        fixture.reconcile()
        fixture.state.resetPresentation()
        XCTAssertEqual(fixture.state.pending, expectedPending)
        XCTAssertNil(fixture.state.switchErrors[fixture.target.id])
        fixture.assertOtherFailures()
        await fixture.state.switchAccount(id: fixture.target.id, manager: fixture.manager) { _ in
            commands += 100
        }
        await fixture.state.switchAccount(id: codexPending.id, manager: fixture.manager) { _ in
            commands += 100
        }
        await fixture.state.switchAccount(id: googlePending.id, manager: fixture.manager) { _ in
            commands += 100
        }
        XCTAssertEqual(commands, 2)
        XCTAssertEqual(fixture.state.pending, expectedPending)
        codexGate.release()
        await codexTask.value
        XCTAssertEqual(fixture.state.pending, [.gemini: googlePending.id])
        XCTAssertNotNil(fixture.state.switchErrors[codexPending.id])
        XCTAssertTrue(fixture.manager.isActive(fixture.target))
        googleGate.release()
        await googleTask.value
        fixture.reconcile()
        XCTAssertTrue(fixture.manager.isActive(googlePending))
        XCTAssertTrue(fixture.state.pending.isEmpty)
        XCTAssertNil(fixture.state.switchErrors[fixture.target.id])
        fixture.assertOtherFailures()
    }

    /// Import a non-secret synthetic credential through the production import path.
    private static func add(
        _ name: String, provider: Provider = .codex, to manager: AccountsManager
    ) async throws -> Account {
        let bytes: Data
        if provider == .gemini {
            bytes = try JSONEncoder().encode(
                GeminiAuth(
                    accessToken: "synthetic-\(name)", refreshToken: "synthetic-refresh",
                    accountEmail: "\(name)@example.invalid"))
        } else {
            bytes = try JSONEncoder().encode(
                CodexAuth(
                    tokens: .init(
                        accessToken: "synthetic-\(name)", refreshToken: "synthetic-refresh",
                        accountID: name)))
        }
        let account = try await manager.importCredentialData(provider: provider, data: bytes)
            .account
        XCTAssertTrue(manager.rename(account, to: name))
        return try XCTUnwrap(manager.accounts.first { $0.id == account.id })
    }

    /// Remove only a caller-owned synthetic snapshot and retain its bytes for the real recovery path.
    private static func removeSnapshot(_ account: Account, at directory: URL) throws
        -> RemovedSnapshot
    {
        let path = directory.appendingPathComponent("isolated-\(account.provider.rawValue)")
            .appendingPathComponent(try XCTUnwrap(account.credentialSnapshot))
        let result = RemovedSnapshot(path: path, bytes: try Data(contentsOf: path))
        try FileManager.default.removeItem(at: path)
        return result
    }

    private func fileBytes(at directory: URL) throws -> [String: Data] {
        let files = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey])!
        var result: [String: Data] = [:]
        for case let file as URL in files
        where (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
            result[file.path] = try Data(contentsOf: file)
        }
        return result
    }
}
