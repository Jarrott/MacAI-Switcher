import Darwin
import Foundation
import XCTest

@testable import AISwitcher

/// Owned synthetic process groups and recorder paths only; never resolves an installed provider.
final class QuotaProcessBoundaryTests: XCTestCase {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    private func executable(_ root: URL, body: String) throws -> URL {
        let path = root.appendingPathComponent("synthetic quota.py")
        try ("#!/usr/bin/python3\n" + body).write(to: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path.path)
        return path
    }

    /// Exercise normal exit, cooperative TERM, resistant TERM and overflow repeatedly;
    /// verify the descendant is gone while a separately created control process survives.
    func testOwnedGroupCleanupNeverSignalsUnrelatedProcess() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let control = Process()
        control.executableURL = URL(fileURLWithPath: "/bin/sleep")
        control.arguments = ["20"]
        try control.run()
        defer {
            if control.isRunning { control.terminate() }
            control.waitUntilExit()
        }
        for mode in ["normal", "cooperative", "resistant", "overflow", "resistant"] {
            let pidFile = root.appendingPathComponent("child.pid")
            try? FileManager.default.removeItem(at: pidFile)
            let encoded = Data(pidFile.path.utf8).base64EncodedString()
            let body = """
                import subprocess, signal, time, sys, base64
                if '\(mode)' in ('resistant', 'overflow'): signal.signal(signal.SIGTERM, signal.SIG_IGN)
                p = subprocess.Popen(['/bin/sleep', '20'])
                with open(base64.b64decode('\(encoded)').decode(), 'w') as f: f.write(str(p.pid))
                if '\(mode)' == 'normal': sys.stdout.write('done'); sys.exit(0)
                if '\(mode)' == 'overflow': sys.stdout.write('x' * 1048577); sys.stdout.flush()
                time.sleep(20)
                """
            let command = try executable(root, body: body)
            let started = Date()
            do {
                let output = try AntigravityUsageCommand.run(
                    executable: command, arguments: [], timeout: 2)
                XCTAssertEqual(mode, "normal")
                XCTAssertEqual(output.status, 0)
                XCTAssertEqual(String(decoding: output.data, as: UTF8.self), "done")
            } catch {
                XCTAssertEqual(
                    error as? GoogleUsageError, mode == "overflow" ? .invalidResponse : .timedOut)
            }
            let child = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8)))
            defer { _ = kill(child, SIGKILL) }
            XCTAssertNotEqual(kill(child, 0), 0, mode)
            XCTAssertLessThan(Date().timeIntervalSince(started), 4)
            XCTAssertTrue(control.isRunning)
            XCTAssertEqual(kill(control.processIdentifier, 0), 0)
        }
    }

    func testCancellationStopsOwnedParentAndDescendant() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let pidFile = root.appendingPathComponent("child.pid")
        let encoded = Data(pidFile.path.utf8).base64EncodedString()
        let command = try executable(
            root,
            body: """
                import subprocess, signal, time, sys, base64
                if '--version' in sys.argv: print('1.5.29'); sys.exit(0)
                signal.signal(signal.SIGTERM, signal.SIG_IGN)
                p = subprocess.Popen(['/bin/sleep', '20'])
                with open(base64.b64decode('\(encoded)').decode(), 'w') as f: f.write(str(p.pid))
                time.sleep(20)
                """)
        let task = Task { try await AntigravityUsageCommand.query(executable: command) }
        let deadline = Date().addingTimeInterval(4)
        while !FileManager.default.fileExists(atPath: pidFile.path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled query must not succeed")
        } catch is CancellationError {}
        let child = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8)))
        defer { _ = kill(child, SIGKILL) }
        XCTAssertNotEqual(kill(child, 0), 0)
    }

    /// Recorder permission/path/parse/empty-quota failures preserve the user's command input/output.
    func testRecorderFailureModesDoNotSuppressOriginalCommand() throws {
        for mode in ["parent-file", "target-directory", "malformed", "empty"] {
            let root = try fixture()
            defer { try? FileManager.default.removeItem(at: root) }
            let blocked = root.appendingPathComponent("blocked")
            let target =
                mode == "parent-file"
                ? blocked.appendingPathComponent("usage.json")
                : root.appendingPathComponent("usage.json")
            if mode == "parent-file" { try Data().write(to: blocked) }
            if mode == "target-directory" {
                try FileManager.default.createDirectory(
                    at: target, withIntermediateDirectories: true)
            }
            let path = root.appendingPathComponent("hook.py")
            try AntigravityUsageStore.makeHookScript(
                usageFilePath: target.path, chainedCommand: "cat; printf CHAINED"
            )
            .write(to: path, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: path.path)
            let raw =
                mode == "malformed"
                ? "not json"
                : mode == "empty"
                    ? #"{"email":"a@example.invalid","quota":{}}"#
                    : #"{"email":"a@example.invalid","quota":{"gemini-5h":{"remaining_fraction":0.4}}}"#
            let process = Process()
            let input = Pipe()
            let output = Pipe()
            process.executableURL = path
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            input.fileHandleForWriting.write(Data(raw.utf8))
            try input.fileHandleForWriting.close()
            process.waitUntilExit()
            let text = String(
                decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
            XCTAssertEqual(text, raw + "CHAINED", mode)
            XCTAssertEqual(process.terminationStatus, 0)
        }
    }
}
