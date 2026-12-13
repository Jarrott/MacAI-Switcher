import Darwin
import Foundation
import XCTest

@testable import AISwitcher

/// Independent synthetic boundary checks; no provider executable, network, or Keychain access.
@MainActor
final class ReviewBoundaryTests: XCTestCase {
    private func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func store(_ directory: URL) -> AntigravityUsageStore {
        AntigravityUsageStore(
            usageFileURL: directory.appendingPathComponent("usage.json"),
            settingsURL: directory.appendingPathComponent("settings.json"),
            hookScriptURL: directory.appendingPathComponent("hook.py"))
    }
    private func script(_ body: String, at path: URL) throws {
        try ("#!/usr/bin/python3\n" + body).write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
    }
    private actor Gate {
        var started = false
        var continuation: CheckedContinuation<Void, Never>?
        func run() async throws -> AntigravityCLIReport {
            started = true
            await withCheckedContinuation { continuation = $0 }
            throw GoogleUsageError.commandFailed
        }
        func release() {
            continuation?.resume()
            continuation = nil
        }
    }

    /// A timed-out supported wrapper must not leave its own synthetic descendant running.
    func testTimeoutCleansDescendants() throws {
        let directory = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("synthetic-agy")
        let pidPath = directory.appendingPathComponent("child.pid")
        let encoded = Data(pidPath.path.utf8).base64EncodedString()
        // Ignored SIGTERM survives exec: test the runner's escalation, not the cooperative path.
        try script(
            "import subprocess, time, base64, signal\nsignal.signal(signal.SIGTERM, signal.SIG_IGN)\np = subprocess.Popen(['/bin/sleep', '20'])\nwith open(base64.b64decode('\(encoded)').decode(), 'w') as f: f.write(str(p.pid))\ntime.sleep(20)\n",
            at: path)
        XCTAssertThrowsError(
            try AntigravityUsageCommand.run(
                executable: path, arguments: ["usage", "--json"], timeout: 0.5)
        ) {
            XCTAssertEqual($0 as? GoogleUsageError, .timedOut)
        }
        let pid = try XCTUnwrap(Int32(String(contentsOf: pidPath, encoding: .utf8)))
        defer { _ = kill(pid, SIGKILL) }
        let alive = kill(pid, 0) == 0
        let probe = Process()
        let statePipe = Pipe()
        probe.executableURL = URL(fileURLWithPath: "/bin/ps")
        probe.arguments = ["-p", String(pid), "-o", "state="]
        probe.standardOutput = statePipe
        probe.standardError = FileHandle.nullDevice
        try probe.run()
        probe.waitUntilExit()
        let state = String(
            decoding: try statePipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertFalse(
            alive,
            "Synthetic descendant remains alive after runner timed out; process state = \(state)")
    }

    /// Removed account callbacks must not recreate orphaned errors after removal.
    func testRemovedAccountRejectsLateFailure() async throws {
        let directory = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let usageStore = store(directory)
        let snapshot = AntigravityUsageSnapshot(
            email: "removed@example.invalid",
            quota: ["gemini-5h": .init(remainingFraction: 0.4)],
            recordedAt: Date().addingTimeInterval(-100), recordingVersion: 2)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(
            AntigravityUsageFile(activeEmail: nil, accounts: [snapshot.email: snapshot])
        ).write(to: usageStore.usageFileURL)
        let gate = Gate()
        let coordinator = AntigravityUsageCoordinator(query: gate.run)
        let manager = isolatedAccountsManager(
            at: directory, antigravityStore: usageStore, antigravityCoordinator: coordinator)
        _ = manager.syncAntigravityAccounts()
        let account = try XCTUnwrap(manager.accounts.first)
        let pending = Task { await manager.refreshAll() }
        while !(await gate.started) { await Task.yield() }
        XCTAssertTrue(manager.remove(account))
        await gate.release()
        await pending.value
        XCTAssertTrue(manager.accounts.isEmpty)
        XCTAssertTrue(
            manager.refreshErrors.isEmpty, "Late result recreated a removed account error")
        await manager.refreshAll()
        XCTAssertNil(manager.lastError, "Orphaned error survives subsequent empty refresh")
    }

    /// Upgrades preserve settings and chained command and never silently install an absent hook.
    func testUpgradeBoundaries() throws {
        let directory = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let usageStore = store(directory)
        try usageStore.upgradeInstalledRecorder()
        XCTAssertFalse(FileManager.default.fileExists(atPath: usageStore.hookScriptURL.path))
        let command = "printf 'CHAINED'"
        let settings: [String: Any] = [
            "model": "synthetic",
            "statusLine": [
                "command": AntigravityUsageStore.shellQuoted(usageStore.hookScriptURL.path),
                "enabled": true, "aiSwitcherPreviousCommand": command, "padding": 2,
            ],
        ]
        let settingsData = try JSONSerialization.data(
            withJSONObject: settings, options: [.sortedKeys])
        try settingsData.write(to: usageStore.settingsURL)
        try script(
            "# user-owned unrelated hook\nprint('unchanged')\n", at: usageStore.hookScriptURL)
        let unrelated = try Data(contentsOf: usageStore.hookScriptURL)
        try usageStore.upgradeInstalledRecorder()
        XCTAssertEqual(try Data(contentsOf: usageStore.hookScriptURL), unrelated)
        try script(
            "# AI Switcher Antigravity (agy) usage recorder hook.\n# synthetic old version\n",
            at: usageStore.hookScriptURL)
        try usageStore.upgradeInstalledRecorder()
        XCTAssertEqual(try Data(contentsOf: usageStore.settingsURL), settingsData)
        XCTAssertEqual(
            try String(contentsOf: usageStore.hookScriptURL, encoding: .utf8),
            AntigravityUsageStore.makeHookScript(
                usageFilePath: usageStore.usageFileURL.path, chainedCommand: command))
        let upgraded = try Data(contentsOf: usageStore.hookScriptURL)
        try usageStore.upgradeInstalledRecorder()
        XCTAssertEqual(try Data(contentsOf: usageStore.hookScriptURL), upgraded)
        try Data("malformed".utf8).write(to: usageStore.settingsURL)
        try usageStore.upgradeInstalledRecorder()
        XCTAssertEqual(try Data(contentsOf: usageStore.settingsURL), Data("malformed".utf8))
        XCTAssertEqual(try Data(contentsOf: usageStore.hookScriptURL), upgraded)
    }

    /// Large stdout is rejected and private stderr cannot enter the returned error.
    func testOutputBoundAndEnvironmentContract() throws {
        let directory = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("synthetic-agy")
        try script(
            "import sys\nsys.stderr.write('synthetic-private-diagnostic')\nsys.stdout.write('x' * 1048577)\n",
            at: path)
        XCTAssertThrowsError(
            try AntigravityUsageCommand.run(
                executable: path, arguments: ["usage", "--json"], timeout: 3)
        ) {
            XCTAssertEqual($0 as? GoogleUsageError, .invalidResponse)
            XCTAssertFalse($0.localizedDescription.contains("synthetic-private-diagnostic"))
        }
        let environment = CLIBrowserLoginService.processEnvironment(
            executableURL: path,
            inherited: [
                "PATH": "/synthetic/bin", "NODE_OPTIONS": "synthetic-node-options",
                "SENTINEL": "synthetic",
            ])
        XCTAssertEqual(environment["NODE_OPTIONS"], "synthetic-node-options")
        XCTAssertEqual(environment["SENTINEL"], "synthetic")
    }

    /// A recorder-only write failure must not suppress the user's existing status command.
    func testRecorderLockFailureStillRunsChainedCommand() throws {
        let directory = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let usageStore = store(directory)
        let generated = AntigravityUsageStore.makeHookScript(
            usageFilePath: usageStore.usageFileURL.path, chainedCommand: "printf 'CHAINED'")
        try generated.write(to: usageStore.hookScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: usageStore.hookScriptURL.path)
        let lock = URL(fileURLWithPath: usageStore.usageFileURL.path + ".lock")
        try Data().write(to: lock)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: lock.path)
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = usageStore.hookScriptURL
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        try input.fileHandleForWriting.write(
            contentsOf: Data(
                #"{"email":"synthetic@example.invalid","quota":{"gemini-5h":{"remaining_fraction":0.5}}}"#
                    .utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        let result = try output.fileHandleForReading.readToEnd() ?? Data()
        XCTAssertEqual(
            String(decoding: result, as: UTF8.self), "CHAINED",
            "Recorder lock failure suppresses the preserved user command")
    }

    /// Cancellation may leave the coalesced read running, but must not invent account state.
    func testCancelledObservationRemainsUnboundAndEndsRefreshing() async throws {
        let directory = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gate = Gate()
        let coordinator = AntigravityUsageCoordinator(query: gate.run)
        let manager = isolatedAccountsManager(
            at: directory, antigravityCoordinator: coordinator, queryCurrentAntigravity: true)
        let pending = Task { await manager.refreshAll() }
        while !(await gate.started) { await Task.yield() }
        pending.cancel()
        await gate.release()
        await pending.value
        XCTAssertTrue(manager.accounts.isEmpty)
        XCTAssertTrue(manager.activeAccountIDs.isEmpty)
        XCTAssertFalse(manager.isRefreshing)
        XCTAssertFalse(manager.currentAntigravityUsage.isRefreshing)
        XCTAssertNil(manager.currentAntigravityUsage.report)
    }
}
