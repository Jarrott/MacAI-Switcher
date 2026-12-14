import Foundation
import XCTest

@testable import AISwitcher

/// Cached-time wording and Codex window diagnostics. Synthetic payloads and fixed clocks only.
final class UsageStatusAndDiagnosticsTests: XCTestCase {
    private let session = UsageService.sessionWindowSeconds
    private let weekly = UsageService.weeklyWindowSeconds

    private func window(_ seconds: Int?, used: Any? = 37.5) -> [String: Any] {
        var d: [String: Any] = ["reset_at": 1_900_012_345]
        if let seconds { d["limit_window_seconds"] = seconds }
        if let used { d["used_percent"] = used }
        return d
    }

    func testCompleteWindowsProduceNoDiagnostic() {
        let reversed: [String: Any] = [
            "rate_limit": ["primary_window": window(weekly), "secondary_window": window(session)]
        ]
        XCTAssertNil(UsageService.codexWindowDiagnostics(reversed))
    }

    func testMissingNullAndLengthlessWindowsAreDescribedWithoutValues() throws {
        let cases: [([String: Any], [String])] = [
            (["secondary_window": window(weekly)], ["primary_window=missing"]),
            (
                ["primary_window": NSNull(), "secondary_window": window(weekly)],
                ["primary_window=null"]
            ),
            (
                ["primary_window": window(nil), "secondary_window": window(weekly)],
                [
                    "primary_window=seconds:missing,used:number",
                    "secondary_window=seconds:\(weekly),used:number",
                ]
            ),
            (
                ["primary_window": window(session, used: nil)],
                ["used:missing", "secondary_window=missing"]
            ),
            // Both lengths present and classifiable, but the 5-hour value is null: the menu
            // shows "--%", so this must be reported (the first version stayed silent here).
            (
                [
                    "primary_window": window(session, used: NSNull()),
                    "secondary_window": window(weekly),
                ],
                ["primary_window=seconds:\(session),used:null"]
            ),
            (
                [
                    "primary_window": window(session, used: "n/a"),
                    "secondary_window": window(weekly),
                ],
                ["primary_window=seconds:\(session),used:other"]
            ),
        ]
        for (rateLimit, expected) in cases {
            let text = try XCTUnwrap(
                UsageService.codexWindowDiagnostics(["rate_limit": rateLimit]))
            for fragment in expected { XCTAssertTrue(text.contains(fragment), text) }
            XCTAssertFalse(text.contains("37.5"), "Usage values must never be logged: \(text)")
            XCTAssertFalse(text.contains("1900012345"), "Reset times must never be logged: \(text)")
        }
        XCTAssertEqual(
            UsageService.codexWindowDiagnostics([:]),
            "rate_limit=missing primary_window=missing secondary_window=missing")
    }

    @MainActor
    func testCachedTimeOmitsDateOnlyWhenToday() {
        let original = LocalizationManager.shared.language
        defer { LocalizationManager.shared.language = original }
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        for language in [AppLanguage.english, .chinese] {
            LocalizationManager.shared.language = language
            let locale = LocalizationManager.shared.locale
            let timeOnly = DateFormatter()
            timeOnly.locale = locale
            timeOnly.timeStyle = .short
            let full = DateFormatter()
            full.locale = locale
            full.dateStyle = .short
            full.timeStyle = .short

            var usage = Usage.empty
            usage.fetchedAt = Calendar.current.startOfDay(for: now).addingTimeInterval(60)
            let today = AccountCardView.usageStatusText(
                usage: usage, awaitingUpdate: true, locale: locale, now: now)
            XCTAssertEqual(
                today,
                String(
                    format: appLocalized("card.usage.cached"),
                    timeOnly.string(from: usage.fetchedAt!)))

            usage.fetchedAt = now.addingTimeInterval(-3 * 86_400)
            let earlier = AccountCardView.usageStatusText(
                usage: usage, awaitingUpdate: true, locale: locale, now: now)
            XCTAssertEqual(
                earlier,
                String(
                    format: appLocalized("card.usage.cached"),
                    full.string(from: usage.fetchedAt!)))
        }
    }
}
