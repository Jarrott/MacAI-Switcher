import AppKit
import Foundation
import SwiftUI
import XCTest

@testable import AISwitcher

/// Opt-in, read-only official quota verification; never part of ordinary isolated regressions.
/// Raw CLI bytes stay in memory. Only allowlisted pool metrics and capability results reach disk.
@MainActor
final class OfficialGoogleLiveVerificationTests: XCTestCase {
    func testOfficialResponseAgainstProductParser() async throws {
        guard let outputPath = ProcessInfo.processInfo.environment["AISWITCHER_VERIFY_AGY_REPORT"]
        else {
            throw XCTSkip("Real official CLI verification is opt-in")
        }
        // Localization changes below must not persist into the user's running app preferences.
        guard ProcessInfo.processInfo.environment["AISWITCHER_RENDER"] != nil else {
            throw XCTSkip("Offscreen localization isolation is required")
        }
        let executable = try XCTUnwrap(CLIBrowserLoginService.executableURL(named: "agy"))
        let versionOutput = try AntigravityUsageCommand.run(
            executable: executable,
            arguments: ["--version"], timeout: 3)
        let version = String(decoding: versionOutput.data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(AntigravityUsageCommand.supportsUsage(version))
        let output = try AntigravityUsageCommand.run(
            executable: executable,
            arguments: ["usage", "--json"], timeout: 15)
        XCTAssertEqual(output.status, 0)
        let sampledAt = Date()
        let parsed = try AntigravityUsageParser.parseCLI(output.data, sampledAt: sampledAt)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: output.data) as? [String: Any])
        let command = try XCTUnwrap(root["command"] as? [String: Any])
        let data = try XCTUnwrap(command["data"] as? [String: Any])
        let groups = try XCTUnwrap(data["groups"] as? [[String: Any]])
        var compared = 0
        for group in groups {
            for bucket in group["buckets"] as? [[String: Any]] ?? [] {
                guard let id = bucket["id"] as? String,
                    let product = parsed.quotas.first(where: { $0.id == id })
                else { continue }
                XCTAssertEqual(product.remainingFraction, bucket["remaining_fraction"] as? Double)
                XCTAssertEqual(product.window.rawValue, bucket["window"] as? String)
                XCTAssertEqual(
                    product.pool,
                    group["name"] as? String == "Gemini Models" ? .gemini : .thirdParty)
                XCTAssertEqual(
                    product.resetsAt,
                    (bucket["reset_time"] as? String).flatMap(ISO8601DateFormatter.parse))
                compared += 1
            }
        }
        XCTAssertEqual(compared, parsed.quotas.count)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = AntigravityUsageStore(
            usageFileURL: directory.appendingPathComponent("usage.json"),
            settingsURL: directory.appendingPathComponent("settings.json"),
            hookScriptURL: directory.appendingPathComponent("hook.sh"))
        let snapshots = ["a@example.invalid", "b@example.invalid"].map { email in
            AntigravityUsageSnapshot(
                email: email,
                quota: ["gemini-5h": .init(remainingFraction: 0.12)],
                recordedAt: sampledAt.addingTimeInterval(-172800), recordingVersion: 2)
        }
        let fixtureEncoder = JSONEncoder()
        fixtureEncoder.dateEncodingStrategy = .secondsSince1970
        try SecureFileWriter.write(
            fixtureEncoder.encode(
                AntigravityUsageFile(
                    activeEmail: nil,
                    accounts: Dictionary(uniqueKeysWithValues: snapshots.map { ($0.email, $0) }))),
            to: store.usageFileURL)
        // Replay the exact real in-memory bytes into the product event path; no second CLI query.
        let responseData = output.data
        let coordinator = AntigravityUsageCoordinator(query: {
            try AntigravityUsageParser.parseCLI(responseData, sampledAt: sampledAt)
        })
        let manager = isolatedAccountsManager(
            at: directory, antigravityStore: store,
            antigravityCoordinator: coordinator, queryCurrentAntigravity: true)
        _ = manager.syncAntigravityAccounts()
        let oldUsage = manager.accounts.map(\.usage)
        let oldIDs = manager.accounts.map(\.id)
        await manager.refreshAll()
        XCTAssertEqual(manager.currentAntigravityUsage.report?.quotas, parsed.quotas)
        XCTAssertEqual(manager.currentAntigravityUsage.report?.sampledAt, sampledAt)
        XCTAssertEqual(manager.accounts.map(\.usage), oldUsage)
        XCTAssertEqual(manager.accounts.map(\.id), oldIDs)
        XCTAssertEqual(oldIDs.count, 2)
        XCTAssertTrue(manager.currentAntigravityUsage.isVisible)
        let publicationVerified =
            manager.currentAntigravityUsage.report?.quotas == parsed.quotas
            && manager.currentAntigravityUsage.report?.sampledAt == sampledAt
            && manager.currentAntigravityUsage.isVisible
        let accountsUnchanged =
            manager.accounts.map(\.usage) == oldUsage
            && manager.accounts.map(\.id) == oldIDs && oldIDs.count == 2
        let loc = LocalizationManager.shared
        let oldLanguage = loc.language
        defer { loc.language = oldLanguage }
        var displayedPercentages: [String: [String: String]] = [:]
        for language in [AppLanguage.english, .chinese] {
            loc.language = language
            // Recompute saved-account error text in this locale; the coordinator reuses the
            // same observation and original time, so this does not issue another CLI query.
            await manager.refreshAll()
            XCTAssertEqual(manager.currentAntigravityUsage.report?.sampledAt, sampledAt)
            XCTAssertEqual(manager.accounts.map(\.usage), oldUsage)
            displayedPercentages[language.rawValue] = Dictionary(
                uniqueKeysWithValues: parsed.quotas.map {
                    ($0.id, GoogleUsageView.percentageText($0.usageWindow))
                })
            let view = CurrentAntigravityUsageView(
                state: manager.currentAntigravityUsage, locale: loc.locale
            )
            .padding(8).frame(width: 320).background(Color(white: 0.1))
            .environment(\.colorScheme, .dark)
            try render(view, to: outputPath + "-" + language.rawValue + "-current.png")
            let menu = MenuContentView(
                accounts: manager, loc: loc, onQuit: {}, solidBackground: true
            )
            .environment(\.colorScheme, .dark)
            try render(menu, to: outputPath + "-" + language.rawValue + "-menu.png")
        }
        struct Evidence: Encodable {
            let source: String
            let version: String
            let sampledAt: Date
            let accountIdentityProven: Bool
            let accountUpdateVerified: Bool
            let modelTurns: Int
            let parserComparisonCount: Int
            let managerPublicationVerified: Bool
            let savedFixtureAccountsUnchanged: Bool
            let readOnlyComponentRendered: Bool
            let displayedPercentages: [String: [String: String]]
            let quotas: [GoogleQuota]
        }
        let report = Evidence(
            source: "official agy usage --json", version: version,
            sampledAt: sampledAt, accountIdentityProven: false, accountUpdateVerified: false,
            modelTurns: root["num_turns"] as? Int ?? -1,
            parserComparisonCount: compared, managerPublicationVerified: publicationVerified,
            savedFixtureAccountsUnchanged: accountsUnchanged, readOnlyComponentRendered: true,
            displayedPercentages: displayedPercentages,
            quotas: parsed.quotas)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try SecureFileWriter.write(encoder.encode(report), to: URL(fileURLWithPath: outputPath))
    }

    /// Render real product views without opening a window, changing focus or touching live accounts.
    private func render(_ view: some View, to path: String) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        let png = try XCTUnwrap(
            NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try SecureFileWriter.write(png, to: URL(fileURLWithPath: path))
    }
}
