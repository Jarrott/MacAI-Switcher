import AppKit
import Foundation
import XCTest

@testable import AISwitcher

final class UsageParsingTests: XCTestCase {
    /// Default persisted Date values use Swift's 2001 reference epoch, not Unix time or quota expiry.
    func testUsageTimestampUsesSwiftReferenceEpoch() throws {
        var usage = Usage.empty
        usage.fetchedAt = Date(timeIntervalSinceReferenceDate: 812_345_678)
        let raw = try JSONEncoder().encode(usage)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        XCTAssertEqual(object["fetchedAt"] as? Double, 812_345_678)
        XCTAssertEqual(try JSONDecoder().decode(Usage.self, from: raw).fetchedAt, usage.fetchedAt)
    }

    /// Both locales distinguish cached readings from updated/unknown data and show their timestamp.
    @MainActor
    func testClaudeUsageStatusLabelsCachedAndUnknownReadings() {
        let original = LocalizationManager.shared.language
        defer { LocalizationManager.shared.language = original }
        for language in [AppLanguage.english, .chinese] {
            LocalizationManager.shared.language = language
            var usage = Usage.empty
            let locale = LocalizationManager.shared.locale
            let pending = AccountCardView.usageStatusText(
                usage: usage, awaitingUpdate: true, locale: locale)
            XCTAssertFalse(pending.isEmpty)
            usage.fetchedAt = Date(timeIntervalSince1970: 1_900_000_000)
            let cached = AccountCardView.usageStatusText(
                usage: usage, awaitingUpdate: true, locale: locale)
            let current = AccountCardView.usageStatusText(
                usage: usage, awaitingUpdate: false, locale: locale)
            XCTAssertNotEqual(cached, current)
            XCTAssertNotEqual(cached, pending)
            XCTAssertTrue(cached.contains(language == .english ? "Cached" : "缓存"))
        }
    }

    /// The Codex backend may reverse or omit windows; classification must use
    /// `limit_window_seconds` instead of trusting primary/secondary position.
    func testCodexWindowsAreClassifiedByDuration() throws {
        let payload: [String: Any] = [
            "rate_limit": [
                "primary_window": [
                    "used_percent": 82.0,
                    "limit_window_seconds": UsageService.weeklyWindowSeconds,
                    "reset_at": 1_800_000_000.0,
                ],
                "secondary_window": [
                    "used_percent": 7.0,
                    "limit_window_seconds": UsageService.sessionWindowSeconds,
                    "reset_at": 1_700_000_000.0,
                ],
            ]
        ]

        let usage = UsageService.parseCodex(payload)

        XCTAssertEqual(try XCTUnwrap(usage.fiveHour.usedFraction), 0.07, accuracy: 0.000_1)
        XCTAssertEqual(try XCTUnwrap(usage.sevenDay.usedFraction), 0.82, accuracy: 0.000_1)
        XCTAssertEqual(
            usage.fiveHour.resetsAt,
            Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    /// Claude reports utilization on a 0...100 scale and ISO-8601 reset dates.
    func testClaudeUsageScaleAndFractionalResetDate() throws {
        let payload: [String: Any] = [
            "five_hour": [
                "utilization": 12.5,
                "resets_at": "2026-08-09T10:11:12.123Z",
            ],
            "seven_day": [
                "utilization": 91,
                "resets_at": "2026-08-10T10:11:12Z",
            ],
        ]

        let usage = UsageService.parseClaude(payload)

        XCTAssertEqual(try XCTUnwrap(usage.fiveHour.usedFraction), 0.125, accuracy: 0.000_1)
        XCTAssertEqual(try XCTUnwrap(usage.sevenDay.usedFraction), 0.91, accuracy: 0.000_1)
        XCTAssertNotNil(usage.fiveHour.resetsAt)
        XCTAssertNotNil(usage.sevenDay.resetsAt)
    }

    /// Gemini `retrieveUserQuota` buckets map to Pro/Flash windows using the most constrained bucket.
    func testGeminiQuotaBucketsPickMostConstrainedPerModelFamily() throws {
        let payload: [String: Any] = [
            "buckets": [
                [
                    "modelId": "gemini-2.5-pro",
                    "remainingFraction": 0.72,
                    "resetTime": "2026-08-09T12:00:00Z",
                    "tokenType": "REQUESTS",
                ],
                [
                    "modelId": "gemini-3-pro-preview",
                    "remainingFraction": 0.45,
                    "resetTime": "2026-08-09T10:00:00Z",
                    "tokenType": "REQUESTS",
                ],
                [
                    "modelId": "gemini-2.5-flash",
                    "remainingFraction": 0.91,
                    "resetTime": "2026-08-09T15:00:00Z",
                    "tokenType": "REQUESTS",
                ],
                [
                    "modelId": "gemini-2.5-flash-lite",
                    "remainingFraction": 0.85,
                    "resetTime": "2026-08-09T11:00:00Z",
                    "tokenType": "REQUESTS",
                ],
            ]
        ]

        let usage = UsageService.parseGemini(payload, discoveredPlan: .pro)

        XCTAssertEqual(try XCTUnwrap(usage.fiveHour.remainingFraction), 0.45, accuracy: 0.000_1)
        XCTAssertEqual(try XCTUnwrap(usage.sevenDay.remainingFraction), 0.85, accuracy: 0.000_1)
        XCTAssertEqual(
            usage.fiveHour.resetsAt,
            ISO8601DateFormatter.parse("2026-08-09T10:00:00Z")
        )
        XCTAssertEqual(
            usage.sevenDay.resetsAt,
            ISO8601DateFormatter.parse("2026-08-09T11:00:00Z")
        )
        XCTAssertEqual(usage.discoveredPlan, .pro)
        XCTAssertNil(usage.resetsAvailable)
    }

    /// Missing or non-numeric Gemini buckets stay unknown and never fabricate zero.
    func testGeminiQuotaMissingOrInvalidFieldsRemainUnknown() {
        let empty = UsageService.parseGemini(["buckets": []])
        XCTAssertNil(empty.fiveHour.usedFraction)
        XCTAssertNil(empty.sevenDay.usedFraction)
        XCTAssertEqual(empty.fiveHour.remainingPercentText, "--%")

        let invalid = UsageService.parseGemini([
            "buckets": [
                ["modelId": "gemini-2.5-pro", "remainingFraction": true],
                ["modelId": "gemini-2.5-flash", "remainingFraction": "not-a-number"],
            ]
        ])
        XCTAssertNil(invalid.fiveHour.usedFraction)
        XCTAssertNil(invalid.sevenDay.usedFraction)
    }

    /// Gemini `loadCodeAssist` extracts both string/object projects and subscription tiers.
    func testGeminiCodeAssistParsesProjectAndTier() {
        let pro = UsageService.parseGeminiCodeAssist([
            "cloudaicompanionProject": "proj-123",
            "paidTier": ["id": "g1-pro-tier", "name": "Google AI Pro"],
            "currentTier": ["id": "free-tier"],
        ])
        XCTAssertEqual(pro.projectID, "proj-123")
        XCTAssertEqual(pro.plan, .pro)

        let ultra = UsageService.parseGeminiCodeAssist([
            "cloudaicompanionProject": ["id": "proj-ultra"],
            "currentTier": ["id": "g1-ultra-tier"],
        ])
        XCTAssertEqual(ultra.projectID, "proj-ultra")
        XCTAssertEqual(ultra.plan, .ultra)

        let standard = UsageService.parseGeminiCodeAssist([
            "currentTier": ["id": "standard-tier"]
        ])
        XCTAssertNil(standard.projectID)
        XCTAssertEqual(standard.plan, .standard)

        let unknown = UsageService.parseGeminiCodeAssist([:])
        XCTAssertNil(unknown.projectID)
        XCTAssertEqual(unknown.plan, .unknown)
    }

    /// The UI reports remaining capacity while provider payloads report consumed capacity.
    func testUsageWindowDisplaysRemainingPercentage() {
        XCTAssertEqual(UsageWindow(usedFraction: 0.93, resetsAt: nil).remainingPercentText, "7%")
        XCTAssertEqual(UsageWindow(usedFraction: 0.19, resetsAt: nil).remainingPercentText, "81%")
        XCTAssertEqual(UsageWindow(usedFraction: 1.7, resetsAt: nil).remainingPercentText, "0%")
        XCTAssertEqual(UsageWindow(usedFraction: -0.2, resetsAt: nil).remainingPercentText, "100%")
        XCTAssertEqual(
            UsageWindow(usedFraction: .infinity, resetsAt: nil).remainingPercentText,
            "--%"
        )
    }

    /// Remaining-quota risk colors use stable, inclusive threshold boundaries.
    func testRemainingQuotaLevelThresholds() {
        XCTAssertEqual(UsageWindow.unknown.remainingQuotaLevel, .unavailable)
        XCTAssertEqual(
            UsageWindow(usedFraction: 0.91, resetsAt: nil).remainingQuotaLevel,
            .critical
        )
        XCTAssertEqual(
            UsageWindow(usedFraction: 0.90, resetsAt: nil).remainingQuotaLevel,
            .warning
        )
        XCTAssertEqual(
            UsageWindow(usedFraction: 0.50, resetsAt: nil).remainingQuotaLevel,
            .warning
        )
        XCTAssertEqual(
            UsageWindow(usedFraction: 0.49, resetsAt: nil).remainingQuotaLevel,
            .healthy
        )
    }

    /// Email local-part matches the labels used by the reference account switcher.
    func testCodexLabelPrefersEmailLocalPartOverProfileName() {
        XCTAssertEqual(
            AccountsManager.preferredCodexLabel(
                email: "alice_dev@example.com",
                name: "Alice Developer"
            ),
            "alice_dev"
        )
        XCTAssertEqual(
            AccountsManager.preferredCodexLabel(email: nil, name: "Bob Developer"),
            "Bob"
        )
    }

    /// Add Account must present the authentication subcommand, not launch a chat session.
    func testProviderLoginCommands() {
        XCTAssertEqual(Provider.codex.cliExecutableName, "codex")
        XCTAssertEqual(Provider.codex.cliLoginArguments, ["login"])
        XCTAssertEqual(Provider.codex.loginCommand, "codex login")
        XCTAssertEqual(Provider.claude.cliExecutableName, "claude")
        XCTAssertEqual(Provider.claude.cliLoginArguments, ["auth", "login"])
        XCTAssertEqual(Provider.claude.loginCommand, "claude auth login")
        XCTAssertEqual(Provider.gemini.cliExecutableName, "gemini")
        XCTAssertEqual(Provider.gemini.cliLoginArguments, [])
        XCTAssertEqual(Provider.gemini.loginCommand, "gemini")
    }

    /// GUI launches must expose the CLI's adjacent runtime before the minimal system PATH.
    func testBrowserLoginEnvironmentPrependsExecutableDirectory() {
        let executable = URL(fileURLWithPath: "/custom/nvm/bin/codex")
        let environment = CLIBrowserLoginService.processEnvironment(
            executableURL: executable,
            inherited: ["PATH": "/usr/bin:/custom/nvm/bin", "LANG": "en_US.UTF-8"]
        )
        let paths = environment["PATH"]?.split(separator: ":").map(String.init)

        XCTAssertEqual(paths?.first, "/custom/nvm/bin")
        XCTAssertEqual(paths?.filter { $0 == "/custom/nvm/bin" }.count, 1)
        XCTAssertTrue(paths?.contains("/opt/homebrew/bin") == true)
        XCTAssertEqual(environment["LANG"], "en_US.UTF-8")
    }

    /// Codex and Gemini OAuth use private temporary homes so cancellation cannot clear live logins.
    func testBrowserLoginIsolationIsEnabledForCodexAndGemini() {
        XCTAssertEqual(
            CLIBrowserLoginService.isolatedHomeEnvironmentVariable(for: .codex),
            "CODEX_HOME"
        )
        XCTAssertEqual(
            CLIBrowserLoginService.isolatedHomeEnvironmentVariable(for: .gemini),
            "GEMINI_CLI_HOME"
        )
        XCTAssertNil(CLIBrowserLoginService.isolatedHomeEnvironmentVariable(for: .claude))
    }

    /// System language resolution must not enumerate the SwiftPM bundle during startup.
    func testPreferredSupportedLanguageUsesKnownLocalePrefixes() {
        XCTAssertEqual(
            LocalizationManager.preferredSupportedLanguage(from: ["zh-Hans-TH", "en-US"]),
            "zh-Hans"
        )
        XCTAssertEqual(
            LocalizationManager.preferredSupportedLanguage(from: ["fr-FR", "en-GB"]),
            "en"
        )
        XCTAssertEqual(
            LocalizationManager.preferredSupportedLanguage(from: ["fr-FR"]),
            "en"
        )
    }

    /// The hover switcher and account cards must present the same account title.
    func testAccountSwitcherTitleIncludesDisplayLabelAndPlan() {
        var account = Account(
            provider: .codex,
            label: "generated",
            customLabel: "user@example.com",
            email: "user@example.com",
            plan: .pro,
            accountID: "synthetic",
            credentialSnapshot: nil
        )
        account.usage = .empty

        XCTAssertEqual(
            AccountSwitcherPopover.title(for: account),
            "user@example.com (Pro)"
        )
    }

    /// Provider sections follow the default company order and respect explicit custom ordering.
    @MainActor
    func testMenuProviderSectionsUseStableCompanyOrder() {
        let claude = Account(provider: .claude, label: "Claude", plan: .pro)
        let codex = Account(provider: .codex, label: "Codex", plan: .plus)
        let gemini = Account(provider: .gemini, label: "Gemini", plan: .pro)

        XCTAssertEqual(
            MenuContentView.visibleProviders(in: [gemini, claude, codex]),
            [.codex, .claude, .gemini]
        )
        XCTAssertEqual(
            MenuContentView.visibleProviders(
                in: [gemini, claude, codex],
                order: [.gemini, .claude, .codex]
            ),
            [.gemini, .claude, .codex]
        )
        XCTAssertEqual(MenuContentView.visibleProviders(in: [claude]), [.claude])
        XCTAssertTrue(MenuContentView.visibleProviders(in: []).isEmpty)
    }

    /// Accumulated runtime uses compact localized units and omits empty day/hour groups.
    @MainActor
    func testRuntimeTextUsesCompactLocalizedUnits() {
        let localization = LocalizationManager()
        let originalLanguage = localization.language
        defer { localization.language = originalLanguage }

        localization.language = .english
        XCTAssertEqual(MenuContentView.runtimeText(45, loc: localization), "0m")
        XCTAssertEqual(MenuContentView.runtimeText(7_500, loc: localization), "2h 5m")
        XCTAssertEqual(MenuContentView.runtimeText(183_840, loc: localization), "2d 3h 4m")

        localization.language = .chinese
        XCTAssertEqual(MenuContentView.runtimeText(7_500, loc: localization), "2小时 5分")
    }

    /// Reset details include only available, unexpired credits in expiry order.
    func testResetCreditDetailsFilterAndSortAvailableRows() throws {
        let now = try XCTUnwrap(ISO8601DateFormatter.parse("2026-08-04T12:00:00Z"))
        let payload: [String: Any] = [
            "credits": [
                [
                    "id": "later", "status": "available",
                    "expires_at": "2026-08-12T12:00:00Z",
                ],
                [
                    "id": "redeemed", "status": "redeemed",
                    "expires_at": "2026-08-06T12:00:00Z",
                ],
                [
                    "id": "expired", "status": "available",
                    "expires_at": "2026-08-03T12:00:00Z",
                ],
                [
                    "id": "earlier", "status": "available",
                    "expires_at": "2026-08-08T12:00:00Z", "title": "Free reset",
                ],
                ["id": "no-expiry", "status": "available"],
            ]
        ]

        let credits = try XCTUnwrap(UsageService.parseResetCreditDetails(payload, now: now))

        XCTAssertEqual(credits.map(\.id), ["earlier", "later", "no-expiry"])
        XCTAssertEqual(credits.first?.title, "Free reset")
    }

    /// Missing/invalid reset-credit values are not equivalent to a real zero.
    func testResetCreditCountPreservesUnknownAndClampsNegativeValues() {
        XCTAssertEqual(UsageService.parseResetCredits(["available_count": 2]), 2)
        XCTAssertEqual(UsageService.parseResetCredits(["available_count": -4]), 0)
        XCTAssertEqual(
            UsageService.parseResetCredits(["available_count": Double.greatestFiniteMagnitude]),
            Int.max)
        XCTAssertNil(UsageService.parseResetCredits([:]))
        XCTAssertNil(UsageService.parseResetCredits(["available_count": true]))
    }

    /// Reset redemption accepts the provider/app-server outcome spellings and
    /// fails closed when a successful-looking body omits a recognized code.
    func testResetOutcomeParserRecognizesOnlyExplicitOutcomes() {
        XCTAssertEqual(UsageService.parseResetOutcome(["code": "reset"]), .reset)
        XCTAssertEqual(
            UsageService.parseResetOutcome(["outcome": "alreadyRedeemed"]),
            .alreadyRedeemed
        )
        XCTAssertEqual(
            UsageService.parseResetOutcome(["result": ["status": "nothing_to_reset"]]),
            .nothingToReset
        )
        XCTAssertEqual(UsageService.parseResetOutcome(["code": "no_credit"]), .noCredit)
        XCTAssertEqual(
            UsageService.parseResetOutcome(["code": "reset_wrong_provider"]),
            .wrongProvider
        )
        XCTAssertNil(UsageService.parseResetOutcome(["success": true]))
        XCTAssertNil(UsageService.parseResetOutcome(["code": "unexpected_success"]))
    }

    /// Every logical redemption carries one UUID idempotency key and includes a
    /// concrete credit only when the provider returned a non-empty identifier.
    func testResetRequestPayloadIsIdempotentAndOmitsBlankCreditID() {
        let idempotencyKey = UUID(uuidString: "123E4567-E89B-12D3-A456-426614174000")!

        XCTAssertEqual(
            UsageService.resetRequestPayload(
                creditID: "credit-1",
                idempotencyKey: idempotencyKey
            ),
            [
                "redeem_request_id": "123e4567-e89b-12d3-a456-426614174000",
                "credit_id": "credit-1",
            ]
        )
        XCTAssertEqual(
            UsageService.resetRequestPayload(
                creditID: "  ",
                idempotencyKey: idempotencyKey
            ),
            ["redeem_request_id": "123e4567-e89b-12d3-a456-426614174000"]
        )
    }

    /// Cancel, Escape-equivalent, and aborted modal responses must never reach
    /// the irreversible reset service; only the first destructive button may proceed.
    @MainActor
    func testResetConfirmationFailsClosedForCancelResponses() {
        XCTAssertTrue(
            ResetCreditAlertPresenter.isConfirmed(.alertFirstButtonReturn)
        )
        XCTAssertFalse(
            ResetCreditAlertPresenter.isConfirmed(.alertSecondButtonReturn)
        )
        XCTAssertFalse(ResetCreditAlertPresenter.isConfirmed(.abort))
        XCTAssertFalse(ResetCreditAlertPresenter.isConfirmed(.stop))
    }

    /// Credential helpers must not leave generated token files group/world-readable.
    func testSecureFileWriterUsesOwnerOnlyPermissions() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let file = directory.appendingPathComponent("credential.json")
        try SecureFileWriter.write(Data("secret".utf8), to: file)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        let permissions = try XCTUnwrap(attributes[.posixPermissions] as? NSNumber)

        XCTAssertEqual(permissions.intValue & 0o777, 0o600)
    }

    /// Settings mutations persist a custom label and never remove a live account.
    @MainActor
    func testAccountSettingsRenameAndRemovalRules() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = isolatedAccountsManager(at: directory, ephemeral: true)
        manager.installMockData()

        let activeAccount = manager.accounts[0]
        let inactiveAccount = manager.accounts[1]
        let claudeAccount = manager.accounts[2]
        let geminiAccount = manager.accounts[3]

        XCTAssertTrue(manager.rename(inactiveAccount, to: "  Secondary  "))
        XCTAssertEqual(manager.accounts[1].displayLabel, "Secondary")
        XCTAssertFalse(manager.rename(inactiveAccount, to: "   "))

        XCTAssertFalse(manager.remove(activeAccount))
        XCTAssertEqual(manager.accounts.count, 4)
        XCTAssertTrue(manager.remove(inactiveAccount))
        XCTAssertEqual(
            manager.accounts.map(\.id),
            [activeAccount.id, claudeAccount.id, geminiAccount.id]
        )
    }
}
