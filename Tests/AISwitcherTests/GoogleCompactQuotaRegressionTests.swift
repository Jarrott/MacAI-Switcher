import AppKit
import SwiftUI
import XCTest

@testable import AISwitcher

/// The actual current-session component must keep all four pools while fitting a compact default.
@MainActor
final class GoogleCompactQuotaRegressionTests: XCTestCase {
    func testDefaultCurrentSessionDoesNotSpendHeightOnExpandedDetails() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        var state = CurrentAntigravityUsage()
        let quotas = GoogleUsagePreview.accounts(stale: false)[0].usage.googleQuotas!
        state.complete(.success(.init(quotas: quotas, sampledAt: Date())))
        XCTAssertEqual(state.report?.quotas.count, 4)
        let loc = LocalizationManager.shared
        let original = loc.language
        defer { loc.language = original }
        for language in [AppLanguage.english, .chinese] {
            loc.language = language
            for width: CGFloat in [284, 552] {
                let host = NSHostingView(
                    rootView:
                        CurrentAntigravityUsageView(state: state, locale: loc.locale)
                        .environment(\.menuPanelContentWidth, width)
                        .frame(width: width).fixedSize(horizontal: false, vertical: true))
                let panel = NSPanel(
                    contentRect: CGRect(x: 0, y: 0, width: width, height: 300),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                panel.isReleasedWhenClosed = false
                panel.contentView = host
                defer {
                    panel.contentView = nil
                    panel.close()
                }
                // Give responsive rows one real native width before observing their natural height.
                host.setFrameSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(350))
                host.layoutSubtreeIfNeeded()
                XCTAssertFalse(panel.isVisible)
                let height = host.fittingSize.height
                print("Compact quota component \(language.rawValue) width \(width): \(height)pt")
                XCTAssertLessThanOrEqual(
                    height, width < 520 ? 280 : 230,
                    "Narrow four-row quota includes short reset dates; wide two-pool layout retains the 230 pt bound"
                )
            }
        }
    }
}
