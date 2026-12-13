import Foundation
import XCTest

@testable import AISwitcher

/// Shared-login tests use a separate synthetic CLI process; no real CLI, Keychain or network is used.
@MainActor
final class ClaudeSharedCredentialTests: XCTestCase {
    /// The external process consumes a refresh generation, then pauses before publishing its replacement.
    /// The usage reader must not race it by sending the already consumed refresh token.
    func testUsageReaderNeverConsumesRefreshOwnedByExternalProcess() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let live = directory.appendingPathComponent("live.json")
        let settings = directory.appendingPathComponent("settings.json")
        let identity = ClaudeAccountIdentity(accountUUID: "synthetic-peer")
        let auth = ClaudeAuth(
            oauth: .init(
                accessToken: "synthetic-access-0",
                refreshToken: "synthetic-refresh-0", expiresAt: 1_000), accountIdentity: identity)
        let store = ClaudeCredentialStore(
            snapshotsDir: directory.appendingPathComponent("snapshots"),
            fileURL: live, readKeychain: { nil }, saveKeychain: { _ in false },
            profiles: ClaudeProfileStore(fileURL: settings))
        let raw = try JSONEncoder().encode(auth)
        let snapshot = try XCTUnwrap(store.snapshot(data: raw, accountID: identity.accountID))
        try SecureFileWriter.write(raw, to: live)
        struct Settings: Encodable { let oauthAccount: ClaudeAccountIdentity }
        try SecureFileWriter.write(
            JSONEncoder().encode(Settings(oauthAccount: identity)), to: settings)
        let account = Account(
            provider: .claude, label: "Synthetic peer", plan: .pro,
            accountID: identity.accountID, credentialSnapshot: snapshot)

        let peer = Process()
        let input = Pipe()
        let output = Pipe()
        peer.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        peer.arguments = [
            "-c",
            """
            import json, os, pathlib, select, sys
            live = pathlib.Path(sys.argv[1])
            credential = json.loads(live.read_text())
            # The mock provider has issued generation 1 to this separate process.
            credential['claudeAiOauth'].update(accessToken='synthetic-access-1',
                refreshToken='synthetic-refresh-1', expiresAt=4102444800000)
            sys.stdout.write('R'); sys.stdout.flush()
            if not select.select([sys.stdin], [], [], 10)[0]: sys.exit(2)
            if sys.stdin.readline().strip() != 'publish': sys.exit(3)
            temporary = live.with_suffix('.next')
            temporary.write_text(json.dumps(credential)); os.chmod(temporary, 0o600)
            os.replace(temporary, live)
            """, live.path,
        ]
        peer.standardInput = input
        peer.standardOutput = output
        peer.standardError = FileHandle.nullDevice
        try peer.run()
        defer {
            try? input.fileHandleForWriting.close()
            if peer.isRunning { peer.terminate() }
        }
        XCTAssertEqual(output.fileHandleForReading.readData(ofLength: 1), Data("R".utf8))

        let server = SharedServer()
        do {
            _ = try await UsageService.fetchClaude(account, store: store, transport: server.send)
            XCTFail("Usage cannot be current before the peer publishes its replacement")
        } catch {}
        let beforePublish = await server.requests
        XCTAssertTrue(
            beforePublish.allSatisfy { $0.httpMethod == "GET" },
            "A separate process owns this refresh chain; usage must never POST the consumed generation"
        )

        try input.fileHandleForWriting.write(contentsOf: Data("publish\n".utf8))
        peer.waitUntilExit()
        XCTAssertEqual(peer.terminationStatus, 0)
        let result = try await UsageService.fetchClaude(
            account, store: store, transport: server.send)
        XCTAssertEqual(result.fiveHour.usedFraction, 0.25)
        XCTAssertEqual(try store.auth(for: account).oauth?.refreshToken, "synthetic-refresh-1")
        let requests = await server.requests
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
    }

    /// Models a provider after a peer consumed generation 0; stores only synthetic requests.
    private actor SharedServer {
        var requests: [URLRequest] = []

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            let status: Int
            let body: String
            if request.httpMethod == "POST" {
                status = 400
                body = #"{"error":"invalid_grant"}"#
            } else if request.value(forHTTPHeaderField: "Authorization")
                == "Bearer synthetic-access-1"
            {
                status = 200
                body = #"{"five_hour":{"utilization":25}}"#
            } else {
                status = 401
                body = "{}"
            }
            return (
                Data(body.utf8),
                HTTPURLResponse(
                    url: request.url!, statusCode: status,
                    httpVersion: nil, headerFields: nil)!
            )
        }
    }
}
