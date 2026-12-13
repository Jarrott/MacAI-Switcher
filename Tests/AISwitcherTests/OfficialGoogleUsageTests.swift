import Foundation
import XCTest

@testable import AISwitcher

/// Official contracts, real process execution, and manager event paths with all stores isolated.
@MainActor
final class OfficialGoogleUsageTests: XCTestCase {
    private let time = Date(timeIntervalSince1970: 1_800_000_000)
    nonisolated private static let response =
        #"{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.8,"reset_time":"2027-01-15T10:00:00Z"},{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.6}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-5h","window":"5h","remaining_fraction":1},{"id":"3p-weekly","window":"weekly","remaining_fraction":0}]}]}}}"#

    private struct Fixture {
        let directory: URL
        let store: AntigravityUsageStore
        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(
                UUID().uuidString)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true)
            store = AntigravityUsageStore(
                usageFileURL: directory.appendingPathComponent("usage.json"),
                settingsURL: directory.appendingPathComponent("settings.json"),
                hookScriptURL: directory.appendingPathComponent("hook.py"))
        }
        func save(_ snapshots: [AntigravityUsageSnapshot]) throws {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            try SecureFileWriter.write(
                encoder.encode(
                    AntigravityUsageFile(
                        activeEmail: snapshots.first?.email,
                        accounts: Dictionary(
                            uniqueKeysWithValues: snapshots.map { ($0.email.lowercased(), $0) }))),
                to: store.usageFileURL)
        }
        func script(_ body: String) throws -> URL {
            let path = directory.appendingPathComponent("synthetic agy.py")
            try ("#!/usr/bin/python3\n" + body).write(to: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: path.path)
            return path
        }
        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date: Date
        init(_ date: Date) { self.date = date }
        func now() -> Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
    }

    private actor Query {
        var count = 0
        var fail = false
        func setFailure(_ value: Bool) { fail = value }
        func run() async throws -> AntigravityCLIReport {
            count += 1
            try await Task.sleep(for: .milliseconds(30))
            if fail { throw GoogleUsageError.commandFailed }
            return try AntigravityUsageParser.parseCLI(
                Data(OfficialGoogleUsageTests.response.utf8), sampledAt: Date())
        }
    }

    private func snapshot(
        email: String = "alice@example.com", at date: Date? = nil,
        remaining: Double = 0.8, version: Int? = 2
    ) -> AntigravityUsageSnapshot {
        AntigravityUsageSnapshot(
            email: email, quota: ["gemini-5h": .init(remainingFraction: remaining)],
            recordedAt: date ?? time, recordingVersion: version)
    }

    private func account(email: String = "alice@example.com") -> Account {
        Account(
            provider: .gemini, label: "synthetic", email: email, plan: .pro,
            accountID: AntigravityUsageStore.accountID(forEmail: email))
    }

    func testOfficialPoolsWindowsAndComplementaryPercentages() throws {
        let report = try AntigravityUsageParser.parseCLI(Data(Self.response.utf8), sampledAt: time)
        XCTAssertEqual(report.sampledAt, time)
        XCTAssertEqual(report.quotas.count, 4)
        let gemini = try XCTUnwrap(report.quotas.first { $0.id == "gemini-5h" })
        XCTAssertEqual(gemini.pool, .gemini)
        XCTAssertEqual(gemini.window, .fiveHour)
        XCTAssertEqual(gemini.usageWindow.usedFraction!, 0.2, accuracy: 0.0001)
        XCTAssertEqual(gemini.usageWindow.remainingPercent, 80)
        XCTAssertTrue(GoogleUsageView.percentageText(gemini.usageWindow).contains("20%"))
        XCTAssertTrue(GoogleUsageView.percentageText(gemini.usageWindow).contains("80%"))
        XCTAssertEqual(
            report.quotas.first { $0.id == "3p-weekly" }?.usageWindow.remainingPercent, 0)
        XCTAssertEqual(report.quotas.first { $0.id == "3p-5h" }?.usageWindow.remainingPercent, 100)
        XCTAssertEqual(UsageWindow.unknown.remainingPercentText, "--%")
        XCTAssertEqual(UsageWindow(usedFraction: 0.2, resetsAt: nil).remainingPercent, 80)
    }

    func testOfficialEmptyMalformedPermissionAndInferenceResponsesFailClosed() {
        let invalid = [
            "{}", "not json",
            Self.response.replacingOccurrences(of: "\"SUCCESS\"", with: "\"ERROR\""),
            Self.response.replacingOccurrences(of: "\"num_turns\":0", with: "\"num_turns\":1"),
            Self.response.replacingOccurrences(of: "\"usage\"", with: "\"other\""),
            Self.response.replacingOccurrences(of: "0.8", with: "true"),
            Self.response.replacingOccurrences(of: "0.8", with: "2.0"),
            Self.response.replacingOccurrences(of: "0.8", with: "null"),
            Self.response.replacingOccurrences(of: "2027-01-15T10:00:00Z", with: "invalid"),
            Self.response.replacingOccurrences(
                of: "\"window\":\"5h\"", with: "\"window\":\"weekly\""),
            Self.response.replacingOccurrences(of: "Gemini Models", with: "Unknown Models"),
            #"{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[]}}}"#,
        ]
        for response in invalid {
            XCTAssertThrowsError(
                try AntigravityUsageParser.parseCLI(Data(response.utf8), sampledAt: time))
        }
    }

    func testTwoDayOldLegacyFutureAndMissingSamplesAreStale() {
        let fresh = AntigravityUsageParser.parseSnapshot(snapshot())
        XCTAssertFalse(fresh.isGoogleUsageStale(at: time))
        XCTAssertTrue(fresh.isGoogleUsageStale(at: time.addingTimeInterval(2 * 86400)))
        XCTAssertTrue(fresh.isGoogleUsageStale(at: time.addingTimeInterval(-1)))
        XCTAssertTrue(Usage.empty.isGoogleUsageStale(at: time))
        XCTAssertTrue(
            AntigravityUsageParser.parseSnapshot(snapshot(version: nil)).isGoogleUsageStale(
                at: time))
        XCTAssertNotEqual(
            GoogleUsageView.statusText(
                usage: fresh, awaitingUpdate: false,
                locale: Locale(identifier: "en"), now: time),
            GoogleUsageView.statusText(
                usage: fresh, awaitingUpdate: false,
                locale: Locale(identifier: "en"), now: time.addingTimeInterval(2 * 86400)))
    }

    func testUnboundOfficialResponseCannotUpdateAnySavedAccount() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let coordinator = AntigravityUsageCoordinator(query: {
            try AntigravityUsageParser.parseCLI(Data(Self.response.utf8), sampledAt: Date())
        })
        for email in ["alice@example.com", "bob@example.com"] {
            do {
                _ = try await UsageService.fetchAntigravity(
                    account(email: email), store: fixture.store,
                    coordinator: coordinator)
                XCTFail("Unbound response must not update saved accounts")
            } catch GoogleUsageError.identityUnconfirmed {}
        }
    }

    func testSameAccountNewStatusLineRecoversButOldWrongAndUnknownIdentityDoNot() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let clock = Clock(time)
        let coordinator = AntigravityUsageCoordinator(
            query: { throw GoogleUsageError.identityUnconfirmed }, now: clock.now)
        try fixture.save([snapshot(remaining: 0.42)])
        var alice = account()
        alice.usage = AntigravityUsageParser.parseSnapshot(
            snapshot(at: time.addingTimeInterval(-172800)))
        let recovered = try await coordinator.fetch(for: alice, store: fixture.store)
        XCTAssertEqual(recovered.fetchedAt, time)
        XCTAssertEqual(recovered.fiveHour.remainingFraction!, 0.42, accuracy: 0.0001)
        alice.usage = recovered
        for candidate in [
            alice, account(email: "bob@example.com"),
            Account(provider: .gemini, label: "unknown", plan: .unknown),
        ] {
            do {
                _ = try await coordinator.fetch(for: candidate, store: fixture.store)
                XCTFail("Must stay pending")
            } catch GoogleUsageError.identityUnconfirmed {}
        }
        try fixture.save([snapshot(version: nil)])
        do {
            _ = try await coordinator.fetch(for: account(), store: fixture.store)
            XCTFail("Legacy sample")
        } catch GoogleUsageError.identityUnconfirmed {}
        try fixture.save([snapshot(at: time.addingTimeInterval(-172800))])
        do {
            _ = try await coordinator.fetch(for: account(), store: fixture.store)
            XCTFail("Stale sample")
        } catch GoogleUsageError.identityUnconfirmed {}
    }

    func testCoalescingCooldownAndNewQueryRecovery() async throws {
        let query = Query()
        let clock = Clock(time)
        let coordinator = AntigravityUsageCoordinator(query: query.run, now: clock.now)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<12 { group.addTask { _ = try await coordinator.read() } }
            try await group.waitForAll()
        }
        var count = await query.count
        XCTAssertEqual(count, 1)
        _ = try await coordinator.read()
        count = await query.count
        XCTAssertEqual(count, 1)
        clock.advance(61)
        await query.setFailure(true)
        do {
            _ = try await coordinator.read()
            XCTFail("Expected failure")
        } catch GoogleUsageError.commandFailed {}
        clock.advance(61)
        await query.setFailure(false)
        let recovered = try await coordinator.read()
        XCTAssertEqual(recovered.quotas.count, 4)
        count = await query.count
        XCTAssertEqual(count, 3)
    }

    func testManagerRefreshPreservesErrorsUntilNewValidSampleAndDoesNotSpreadQuota() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let clock = Clock(time)
        let coordinator = AntigravityUsageCoordinator(
            query: { throw GoogleUsageError.identityUnconfirmed }, now: clock.now)
        try fixture.save([
            snapshot(at: time.addingTimeInterval(-172800)),
            snapshot(email: "bob@example.com", at: time.addingTimeInterval(-172800)),
        ])
        let manager = isolatedAccountsManager(
            at: fixture.directory, antigravityStore: fixture.store,
            antigravityCoordinator: coordinator)
        _ = manager.syncAntigravityAccounts()
        await manager.refreshAll()
        let alice = try XCTUnwrap(manager.accounts.first { $0.email == "alice@example.com" })
        let bob = try XCTUnwrap(manager.accounts.first { $0.email == "bob@example.com" })
        XCTAssertNotNil(manager.refreshError(for: alice))
        XCTAssertEqual(alice.usage.fetchedAt, time.addingTimeInterval(-172800))
        _ = manager.syncAntigravityAccounts()
        XCTAssertNotNil(manager.refreshError(for: alice))
        try fixture.save([
            snapshot(remaining: 0.23),
            snapshot(email: "bob@example.com", at: time.addingTimeInterval(-172800)),
        ])
        await manager.refreshAll(retryingRejectedLogins: true)
        let updated = try XCTUnwrap(manager.accounts.first { $0.id == alice.id })
        XCTAssertNil(manager.refreshError(for: updated))
        XCTAssertEqual(updated.usage.fetchedAt, time)
        XCTAssertEqual(updated.usage.fiveHour.remainingFraction!, 0.23, accuracy: 0.0001)
        XCTAssertEqual(
            manager.accounts.first { $0.id == bob.id }?.usage.fetchedAt, bob.usage.fetchedAt)
        XCTAssertNotNil(manager.refreshError(for: bob))
    }

    func testOrdinaryGeminiPublicAndManagerEntrypointsStayUnavailable() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let manager = isolatedAccountsManager(at: fixture.directory, fetchUsage: UsageService.fetch)
        let imported = try await manager.importCredentialData(
            provider: .gemini,
            data: Data(
                #"{"access_token":"synthetic","refresh_token":"synthetic","email":"test@example.com"}"#
                    .utf8))
        for manual in [false, true] {
            await manager.refreshAll(retryingRejectedLogins: manual)
            XCTAssertNotNil(manager.refreshError(for: imported.account))
            XCTAssertNil(manager.accounts.first?.usage.fetchedAt)
        }
        do {
            _ = try await UsageService.fetch(for: imported.account)
            XCTFail("Unavailable")
        } catch GoogleUsageError.subscriptionUnavailable {}
    }

    func testMissingOldAndMalformedCLIVersionsNeverRunUsage() async throws {
        do {
            _ = try await AntigravityUsageCommand.query(executable: nil)
            XCTFail("Missing CLI")
        } catch GoogleUsageError.cliMissing {}
        for version in ["1.5.21", "1.4.9", "unknown", "1.5.22-beta"] {
            XCTAssertFalse(AntigravityUsageCommand.supportsUsage(version))
        }
        for version in ["1.5.22", "1.5.27", "1.5.29", "2.0.0"] {
            XCTAssertTrue(AntigravityUsageCommand.supportsUsage(version))
        }
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let path = try fixture.script(
            "import sys\nassert sys.argv[1:] == [\"--version\"]\nprint(\"1.5.21\")\n")
        do {
            _ = try await AntigravityUsageCommand.query(executable: path)
            XCTFail("Old CLI")
        } catch GoogleUsageError.cliOutdated {}
    }

    func testRealProcessRunnerNormalTimeoutPermissionsAndSafeArgv() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let encoded = Data(Self.response.utf8).base64EncodedString()
        let path = try fixture.script(
            "import sys, base64\nif sys.argv[1:] == [\"--version\"]: print(\"1.5.29\")\nelse:\n assert sys.argv[1:] == [\"usage\", \"--json\"]\n print(base64.b64decode(\"\(encoded)\").decode())\n"
        )
        let report = try await AntigravityUsageCommand.query(executable: path)
        XCTAssertEqual(report.quotas.count, 4)
        _ = try fixture.script("import time\ntime.sleep(10)\n")
        XCTAssertThrowsError(
            try AntigravityUsageCommand.run(executable: path, arguments: [], timeout: 0.05)
        ) {
            XCTAssertEqual($0 as? GoogleUsageError, .timedOut)
        }
        _ = try fixture.script(
            "import sys\nif sys.argv[1:] == [\"--version\"]: print(\"1.5.29\")\nelse:\n print(\"private diagnostic\", file=sys.stderr)\n sys.exit(13)\n"
        )
        do {
            _ = try await AntigravityUsageCommand.query(executable: path)
            XCTFail("Permission failure")
        } catch GoogleUsageError.commandFailed {}
    }
}
