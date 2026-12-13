import AppKit
import SwiftUI
import XCTest

@testable import AISwitcher

/// Native geometry/controlled state tests; these do not claim physical button or AX input coverage.
@MainActor
final class MultiAccountMenuTests: XCTestCase {
    override func setUpWithError() throws {
        if let language = ProcessInfo.processInfo.environment["AISWITCHER_LANG"] {
            LocalizationManager.shared.language = AppLanguage(rawValue: language) ?? .english
        }
    }
    func testBoundedProductionViewportAndNavigation() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.finishLaunching()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let loc = LocalizationManager.shared
        let old = loc.language
        defer { loc.language = old }
        var rows: [[String: Any]] = []
        for language in [AppLanguage.english, .chinese] {
            loc.language = language
            for count in [0, 2, 4, 12, 30] {
                let manager = try await multiAccountFixture(
                    at: base.appendingPathComponent("\(count)"), count: count)
                for style in [NSScroller.Style.overlay, .legacy] {
                    for screenHeight: CGFloat in [600, 1014] {
                        let fixture = MenuNativeTestHost(
                            manager: manager, height: screenHeight, style: style)
                        defer { fixture.close() }
                        try await fixture.settle()
                        let scrolls = fixture.scrollViews()
                        XCTAssertEqual(scrolls.count, 1, "Only the middle document scrolls")
                        let scroll = try XCTUnwrap(scrolls.first)
                        let document = try XCTUnwrap(scroll.documentView)
                        XCTAssertLessThanOrEqual(
                            fixture.host.bounds.height, min(640, screenHeight - 8) + 1)
                        XCTAssertEqual(document.bounds.width, scroll.contentSize.width, accuracy: 1)
                        XCTAssertEqual(scroll.contentSize.width, 584, accuracy: 1)
                        let viewportFrame = scroll.convert(scroll.bounds, to: fixture.host)
                        XCTAssertGreaterThan(
                            viewportFrame.minY, 0, "Fixed actions remain outside the viewport")
                        XCTAssertLessThan(
                            viewportFrame.maxY, fixture.host.bounds.height,
                            "Fixed navigation remains outside the viewport")
                        XCTAssertEqual(scroll.scrollerStyle, style)
                        let name =
                            "\(language.rawValue)-\(count)-h\(Int(screenHeight))-\(style.rawValue)"
                        try fixture.capture(name + "-top")
                        fixture.browser.locateCLI()
                        try await fixture.settle()
                        if document.bounds.height > scroll.contentSize.height {
                            let expected =
                                document.isFlipped
                                ? document.bounds.maxY : scroll.contentSize.height
                            XCTAssertEqual(scroll.documentVisibleRect.maxY, expected, accuracy: 2)
                        }
                        try fixture.capture(name + "-bottom")
                        rows.append([
                            "case": name, "panelWidth": fixture.host.bounds.width,
                            "panelHeight": fixture.host.bounds.height,
                            "documentHeight": document.bounds.height,
                            "clipHeight": scroll.contentSize.height,
                            "clipWidth": scroll.contentSize.width,
                        ])
                    }
                }
            }
        }
        if let path = ProcessInfo.processInfo.environment["AISWITCHER_UI_EVIDENCE"] {
            try JSONSerialization.data(
                withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]
            )
            .write(
                to: URL(fileURLWithPath: path).appendingPathComponent("native-measurements.json"))
        }
    }

    func testFiltersDetailsNarrowScreenAndPopoverConverge() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        for provider in [Provider?.none, .codex, .gemini] {
            let manager = try await multiAccountFixture(
                at: directory, count: 30, only: provider, longNames: true)
            for style in [NSScroller.Style.legacy, .overlay] {
                let fixture = MenuNativeTestHost(manager: manager, style: style)
                defer { fixture.close() }
                try await fixture.settle()
                let scroll = try XCTUnwrap(fixture.scrollViews().first)
                for width: CGFloat in [300, 1440] {
                    fixture.screen.size.width = width
                    try await fixture.settle()
                    XCTAssertLessThanOrEqual(
                        scroll.documentView!.bounds.width, scroll.contentSize.width + 1)
                    XCTAssertEqual(scroll.documentVisibleRect.minX, 0, accuracy: 1)
                    XCTAssertLessThanOrEqual(fixture.host.bounds.height, 593)
                    if width == 300 {
                        try fixture.capture(
                            "narrow-\(provider?.rawValue ?? "mixed")-\(style.rawValue)")
                    }
                }
                let id = try XCTUnwrap(manager.orderedAccounts.last?.id)
                fixture.browser.toggleDetails(id)
                try await fixture.settle()
                try fixture.capture(
                    "long-\(provider?.rawValue ?? "mixed")-\(style.rawValue)-detail")
                fixture.browser.query = "no matching account"
                try await fixture.settle()
                XCTAssertNil(fixture.browser.expandedAccountID)
                XCTAssertLessThanOrEqual(fixture.host.bounds.height, 592)
                XCTAssertLessThan(
                    scroll.documentView!.bounds.height, 1000,
                    "No-match keeps the independent CLI but removes saved rows")
                try fixture.capture("no-match-\(style.rawValue)")
                fixture.browser.query = ""
                try await fixture.settle()
                XCTAssertEqual(fixture.host.bounds.height, 592, accuracy: 1)
                fixture.browser.provider = provider ?? .claude
                try await fixture.settle()
                if let current = manager.activeAccountIDs[provider ?? .claude] {
                    fixture.browser.locateCurrent(provider ?? .claude, manager: manager)
                    try await fixture.settle()
                    XCTAssertEqual(fixture.browser.scrollRequest?.target, .account(current))
                }
                NotificationCenter.default.post(
                    name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
                try await fixture.settle()
                XCTAssertEqual(scroll.scrollerStyle, style)
            }
        }
    }
    /// Short results must collapse naturally; only-CLI and error samples remain separate states.
    func testEmptyLoadingErrorsAndBoundedExplicitSwitcher() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        for count in [0, 2] {
            let manager = try await multiAccountFixture(at: directory, count: count, cli: false)
            let fixture = MenuNativeTestHost(manager: manager)
            defer { fixture.close() }
            try await fixture.settle()
            XCTAssertLessThan(fixture.host.bounds.height, 592)
            try fixture.capture("short-\(count)")
            fixture.browser.query = "no match"
            try await fixture.settle()
            XCTAssertLessThan(fixture.host.bounds.height, 350)
        }
        let manager = isolatedAccountsManager(
            at: directory,
            antigravityCoordinator: AntigravityUsageCoordinator(query: {
                try await Task.sleep(for: .milliseconds(150))
                throw GoogleUsageError.cliMissing
            }), queryCurrentAntigravity: true,
            fetchUsage: { account in
                try await Task.sleep(for: .milliseconds(150))
                throw UsageService.FetchError.noCredentials
            })
        manager.installMockData(codexAuthError: true, claudeAuthError: .waitingForCLI)
        let fixture = MenuNativeTestHost(manager: manager)
        defer { fixture.close() }
        let refresh = Task { await manager.refreshAll() }
        try await fixture.settle()
        try fixture.capture("loading")
        await refresh.value
        try await fixture.settle()
        try fixture.capture("errors-cached-and-unknown")
        fixture.browser.toggleDetails(try XCTUnwrap(manager.accounts.first?.id))
        try await fixture.settle()
        try fixture.capture("error-detail")
        let inactive = try XCTUnwrap(manager.accounts.first { !manager.isActive($0) })
        let activeBeforeFailure = manager.activeAccountIDs
        await fixture.browser.switchAccount(id: inactive.id, manager: manager)
        fixture.browser.query = "hide failed account"
        try await fixture.settle()
        XCTAssertNotNil(fixture.browser.switchErrors[inactive.id])
        XCTAssertEqual(manager.activeAccountIDs, activeBeforeFailure)
        try fixture.capture("switch-failure-filtered")
        fixture.browser.locateAccount(inactive.id, manager: manager)
        try await fixture.settle()
        try fixture.capture("switch-failure-located")

        let many = try await multiAccountFixture(
            at: directory.appendingPathComponent("many"), count: 30)
        let panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 252, height: 500),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let host = MenuPanelHostingView(
            content: AnyView(
                AccountSwitcherPopover(
                    accounts: many,
                    loc: LocalizationManager.shared, solidBackground: true,
                    onSelect: { _ in XCTFail("Rendering must not switch") },
                    onOpenSettings: {})), maximumSize: CGSize(width: 1440, height: 592),
            scrollerStyle: .legacy
        ) { size in panel.setContentSize(size) }
        panel.contentView = host
        defer {
            panel.contentView = nil
            panel.close()
        }
        for _ in 0..<10 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(panel.isVisible)
        XCTAssertLessThanOrEqual(host.bounds.height, 592)
        func scrolls(_ view: NSView) -> [MenuPanelScrollView] {
            (view as? MenuPanelScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
        }
        let scroll = try XCTUnwrap(scrolls(host).first)
        XCTAssertEqual(scroll.contentSize.width, 252, accuracy: 1)
        XCTAssertGreaterThan(scroll.documentView!.bounds.height, scroll.contentSize.height)
        XCTAssertEqual(scrolls(host).count, 1)
    }

}
