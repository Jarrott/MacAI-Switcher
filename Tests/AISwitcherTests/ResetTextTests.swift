import Foundation
import XCTest

@testable import AISwitcher

/// Quota reset labels: a reset within the next 24 hours shows its clock time, later or passed
/// resets keep the short date, and unknown stays unknown. Fixed clock and time zone only.
final class ResetTextTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)
    private let zh = Locale(identifier: "zh-Hans")
    private let en = Locale(identifier: "en_US")

    private func clock(_ date: Date, _ locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.setLocalizedDateFormatFromTemplate("Hm")
        return formatter.string(from: date)
    }

    func testResetWithinADayShowsClockTime() {
        for offset: TimeInterval in [60, 2 * 3600, 5 * 3600, 86_400] {
            let reset = now.addingTimeInterval(offset)
            for locale in [zh, en] {
                let text = MenuQuotaRow.resetText(reset, locale: locale, now: now)
                XCTAssertEqual(text, clock(reset, locale), "offset \(offset)")
                XCTAssertTrue(text.contains(":"), "Expected a clock time, got \(text)")
            }
        }
    }

    func testLaterOrPassedResetKeepsShortDate() {
        for offset: TimeInterval in [86_401, 6 * 86_400, -60] {
            let reset = now.addingTimeInterval(offset)
            XCTAssertFalse(
                MenuQuotaRow.resetText(reset, locale: zh, now: now).contains(":"),
                "offset \(offset)")
            XCTAssertFalse(
                MenuQuotaRow.resetText(reset, locale: en, now: now).contains(":"),
                "offset \(offset)")
        }
    }

    func testUnknownResetStaysUnknown() {
        XCTAssertEqual(MenuQuotaRow.resetText(nil, locale: zh, now: now), "--")
    }
}
