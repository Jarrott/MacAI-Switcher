import Foundation
import XCTest

@testable import AISwitcher

/// Cached-time wording and Codex windows a plan does not have. Synthetic payloads and fixed
/// clocks only.
final class UsageStatusTests: XCTestCase {
    private let session = UsageService.sessionWindowSeconds
    private let weekly = UsageService.weeklyWindowSeconds

    private func window(_ seconds: Int) -> [String: Any] {
        ["limit_window_seconds": seconds, "used_percent": 37.5, "reset_at": 1_900_012_345]
    }

    private func parse(_ rateLimit: [String: Any]) -> Usage {
        UsageService.parseCodex(["rate_limit": rateLimit])
    }

    /// Only a weekly window, in any position or beside a null/absent slot, means no 5-hour limit.
    func testWeeklyOnlyResponseMarksFiveHourAsNotLimited() {
        let shapes: [[String: Any]] = [
            ["secondary_window": window(weekly)],
            ["primary_window": NSNull(), "secondary_window": window(weekly)],
            ["primary_window": window(weekly)],
        ]
        for shape in shapes {
            let usage = parse(shape)
            XCTAssertTrue(usage.fiveHour.isNotLimited, "\(shape)")
            XCTAssertNil(usage.fiveHour.usedFraction, "No limit must never become a value")
            XCTAssertEqual(usage.fiveHour.remainingQuotaLevel, .unavailable)
            XCTAssertEqual(usage.sevenDay.usedFraction ?? -1, 0.375, accuracy: 0.000001)
            XCTAssertFalse(usage.sevenDay.isNotLimited)
        }
    }

    /// Both windows parse normally; responses without a classified weekly window stay unknown.
    func testOtherShapesNeverInferNoLimit() {
        let both = parse(["primary_window": window(session), "secondary_window": window(weekly)])
        XCTAssertFalse(both.fiveHour.isNotLimited)
        XCTAssertEqual(both.fiveHour.usedFraction ?? -1, 0.375, accuracy: 0.000001)

        let unknownShapes: [[String: Any]] = [
            [:],
            ["primary_window": NSNull(), "secondary_window": NSNull()],
            ["primary_window": window(session)],
        ]
        for shape in unknownShapes {
            let usage = parse(shape)
            XCTAssertFalse(usage.fiveHour.isNotLimited, "\(shape)")
            XCTAssertFalse(usage.sevenDay.isNotLimited, "\(shape)")
        }
        XCTAssertFalse(UsageService.parseCodex([:]).fiveHour.isNotLimited)
    }

    /// Older snapshots without the field still decode as unknown; the new state round-trips.
    func testNoLimitPersistsAndLegacySnapshotsDecode() throws {
        let legacy = try JSONDecoder().decode(
            UsageWindow.self, from: Data(#"{"usedFraction":null,"resetsAt":null}"#.utf8))
        XCTAssertFalse(legacy.isNotLimited)
        XCTAssertEqual(legacy, .unknown)

        let encoded = try JSONEncoder().encode(UsageWindow.notLimited)
        XCTAssertEqual(try JSONDecoder().decode(UsageWindow.self, from: encoded), .notLimited)
        XCTAssertNotEqual(UsageWindow.notLimited, .unknown)
        XCTAssertFalse(
            String(decoding: try JSONEncoder().encode(UsageWindow.unknown), as: UTF8.self)
                .contains("noLimit"),
            "Unknown windows keep the previous persisted shape")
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
