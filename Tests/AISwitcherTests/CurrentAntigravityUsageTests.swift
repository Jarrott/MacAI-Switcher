import Foundation
import XCTest

@testable import AISwitcher

/// Exercises the actual manager refresh event while isolating every provider directory and transport.
@MainActor
final class CurrentAntigravityUsageTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date = Date()
        func now() -> Date { lock.withLock { date } }
        func advance() { lock.withLock { date.addTimeInterval(61) } }
    }

    private actor Query {
        var count = 0
        private var response = Query.response(remaining: 0.42)
        private var failure: GoogleUsageError?
        func set(response: String, failure: GoogleUsageError? = nil) {
            self.response = response
            self.failure = failure
        }
        func run(at time: Date) async throws -> AntigravityCLIReport {
            count += 1
            try await Task.sleep(for: .milliseconds(20))
            if let failure { throw failure }
            return try AntigravityUsageParser.parseCLI(Data(response.utf8), sampledAt: time)
        }
        static func response(remaining: Double) -> String {
            #"{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":\#(remaining)}]}]}}}"#
        }
    }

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
                hookScriptURL: directory.appendingPathComponent("hook.sh"))
            let snapshots = ["a@example.invalid", "b@example.invalid"].enumerated().map {
                index, email in
                AntigravityUsageSnapshot(
                    email: email,
                    quota: ["gemini-5h": .init(remainingFraction: Double(index + 1) / 10)],
                    recordedAt: Date(timeIntervalSince1970: 1_700_000_000), recordingVersion: 2)
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            try SecureFileWriter.write(
                encoder.encode(
                    AntigravityUsageFile(
                        activeEmail: snapshots[0].email,
                        accounts: Dictionary(uniqueKeysWithValues: snapshots.map { ($0.email, $0) })
                    )),
                to: store.usageFileURL)
        }
        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }

    func testManagerPublishesUnboundOfficialQuotaWithoutAddingAccounts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let time = Date()
        let quota = GoogleQuota(
            id: "gemini-5h", pool: .gemini, window: .fiveHour,
            remainingFraction: 0.42, resetsAt: nil)
        let coordinator = AntigravityUsageCoordinator(query: {
            AntigravityCLIReport(quotas: [quota], sampledAt: time)
        })
        let manager = isolatedAccountsManager(
            at: directory, antigravityCoordinator: coordinator,
            queryCurrentAntigravity: true)

        await manager.refreshAll()

        XCTAssertEqual(manager.currentAntigravityUsage.report?.quotas, [quota])
        XCTAssertEqual(manager.currentAntigravityUsage.report?.sampledAt, time)
        XCTAssertTrue(manager.currentAntigravityUsage.isVisible)
        XCTAssertTrue(manager.accounts.isEmpty)
        XCTAssertTrue(manager.activeAccountIDs.isEmpty)
    }

    func testConsecutiveContextsUpdateOnlyCurrentCardAndCoalesceWithSavedAccounts() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let clock = Clock()
        let query = Query()
        let coordinator = AntigravityUsageCoordinator(
            query: { try await query.run(at: clock.now()) }, now: clock.now)
        let manager = isolatedAccountsManager(
            at: fixture.directory, ephemeral: false,
            antigravityStore: fixture.store, antigravityCoordinator: coordinator,
            queryCurrentAntigravity: true)
        _ = manager.syncAntigravityAccounts()
        let old = manager.accounts.map(\.usage)
        let ids = manager.accounts.map(\.id)
        let active = manager.activeAccountIDs
        let storageBefore = try Data(contentsOf: fixture.store.usageFileURL)
        async let first: Void = manager.refreshAll()
        async let overlap: Void = manager.refreshAll(retryingRejectedLogins: true)
        _ = await (first, overlap)
        var count = await query.count
        XCTAssertEqual(count, 1)
        let firstTime = try XCTUnwrap(manager.currentAntigravityUsage.report?.sampledAt)
        let firstText = CurrentAntigravityUsageView.statusText(
            state: manager.currentAntigravityUsage,
            locale: Locale(identifier: "en"), now: clock.now())
        await manager.refreshAll()
        count = await query.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(manager.currentAntigravityUsage.report?.sampledAt, firstTime)
        clock.advance()
        await query.set(response: Query.response(remaining: 0.79))
        await manager.refreshAll(retryingRejectedLogins: true)
        count = await query.count
        XCTAssertEqual(count, 2)
        XCTAssertEqual(
            manager.currentAntigravityUsage.report?.quotas.first?.remainingFraction, 0.79)
        XCTAssertEqual(manager.currentAntigravityUsage.report?.sampledAt, clock.now())
        XCTAssertNotEqual(
            firstText,
            CurrentAntigravityUsageView.statusText(
                state: manager.currentAntigravityUsage,
                locale: Locale(identifier: "en"), now: clock.now()))
        XCTAssertEqual(manager.accounts.map(\.usage), old)
        XCTAssertEqual(manager.accounts.map(\.id), ids)
        XCTAssertEqual(manager.activeAccountIDs, active)
        XCTAssertEqual(try Data(contentsOf: fixture.store.usageFileURL), storageBefore)
        XCTAssertTrue(manager.accounts.allSatisfy { manager.refreshError(for: $0) != nil })

        // Restart cannot restore the unbound CLI observation or imply identity continuity.
        let restarted = isolatedAccountsManager(
            at: fixture.directory, ephemeral: false,
            antigravityStore: fixture.store, queryCurrentAntigravity: true)
        XCTAssertEqual(restarted.accounts.map(\.usage), old)
        XCTAssertNil(restarted.currentAntigravityUsage.report)
        XCTAssertFalse(restarted.currentAntigravityUsage.isVisible)
        XCTAssertTrue(restarted.currentAntigravityUsage.isAwaitingUpdate(at: clock.now()))
    }

    func testInvalidEmptyFailedTimeoutAndMissingCLIRetainSuccessThenRecover() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let clock = Clock()
        let query = Query()
        let coordinator = AntigravityUsageCoordinator(
            query: { try await query.run(at: clock.now()) }, now: clock.now)
        let manager = isolatedAccountsManager(
            at: fixture.directory, antigravityStore: fixture.store,
            antigravityCoordinator: coordinator, queryCurrentAntigravity: true)
        _ = manager.syncAntigravityAccounts()
        let old = manager.accounts.map(\.usage)
        await manager.refreshAll()
        let valid = try XCTUnwrap(manager.currentAntigravityUsage.report)
        let failures: [(String, GoogleUsageError?, GoogleUsageError)] = [
            (
                #"{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[]}}}"#,
                nil, .quotaUnavailable
            ),
            ("not json", nil, .invalidResponse),
            ("", .commandFailed, .commandFailed), ("", .timedOut, .timedOut),
            ("", .cliMissing, .cliMissing), ("", .cliOutdated, .cliOutdated),
        ]
        for (response, failure, expected) in failures {
            clock.advance()
            await query.set(response: response, failure: failure)
            await manager.refreshAll()
            XCTAssertEqual(manager.currentAntigravityUsage.error, expected)
            XCTAssertEqual(manager.currentAntigravityUsage.report?.quotas, valid.quotas)
            XCTAssertEqual(manager.currentAntigravityUsage.report?.sampledAt, valid.sampledAt)
            XCTAssertTrue(manager.currentAntigravityUsage.isAwaitingUpdate(at: clock.now()))
            XCTAssertTrue(manager.currentAntigravityUsage.isVisible)
            XCTAssertEqual(manager.accounts.map(\.usage), old)
        }
        clock.advance()
        await query.set(response: Query.response(remaining: 0.61))
        await manager.refreshAll()
        XCTAssertEqual(
            manager.currentAntigravityUsage.report?.quotas.first?.remainingFraction, 0.61)
        XCTAssertEqual(manager.currentAntigravityUsage.report?.sampledAt, clock.now())
        XCTAssertNil(manager.currentAntigravityUsage.error)
        XCTAssertFalse(manager.currentAntigravityUsage.isAwaitingUpdate(at: clock.now()))
        XCTAssertEqual(manager.accounts.map(\.usage), old)
    }

    func testObservationAgeAndMissingCLIVisibility() {
        var state = CurrentAntigravityUsage()
        state.complete(.failure(.cliMissing))
        XCTAssertFalse(state.isVisible)
        let time = Date()
        let quota = GoogleQuota(
            id: "gemini-5h", pool: .gemini, window: .fiveHour,
            remainingFraction: 0.42, resetsAt: nil)
        state.complete(.success(.init(quotas: [quota], sampledAt: time)))
        XCTAssertFalse(state.isAwaitingUpdate(at: time))
        XCTAssertTrue(state.isAwaitingUpdate(at: time.addingTimeInterval(172800)))
        XCTAssertTrue(state.isAwaitingUpdate(at: time.addingTimeInterval(-1)))
        state.complete(.success(.init(quotas: [], sampledAt: time.addingTimeInterval(60))))
        XCTAssertEqual(state.report?.sampledAt, time)
        XCTAssertEqual(state.report?.quotas, [quota])
        XCTAssertEqual(state.error, .quotaUnavailable)
    }
}
