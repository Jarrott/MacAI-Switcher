import AppKit
import SwiftUI
import XCTest

@testable import AISwitcher

/// Real hidden panel/scroll/hosting layout with synthetic, fully isolated providers.
/// Disclosure state is injected for rendering; this does not claim a live keyboard/pointer test.
@MainActor
final class GoogleQuotaDisclosureTests: XCTestCase {
    @Observable final class Expansion { var value = false }

    private struct Menu: View {
        let manager: AccountsManager
        let loc: LocalizationManager
        let expansion: Expansion
        var body: some View {
            MenuContentView(accounts: manager, loc: loc, onQuit: {}, solidBackground: true)
                .environment(\.googleQuotaDetailsExpandedForPreview, expansion.value)
                .environment(\.locale, loc.locale)
        }
    }

    @MainActor private final class Owner {
        var panel: NSPanel?
        var screen = CGRect(x: -1728, y: -200, width: 1728, height: 600)
        var bottomAnchor = false
        func resize(_ size: CGSize) {
            panel?.setFrame(
                MenuPanelLayout.frame(
                    content: size,
                    anchor: CGRect(
                        x: screen.maxX - 24,
                        y: bottomAnchor ? screen.minY : screen.maxY, width: 24, height: 24),
                    visibleFrame: screen), display: false)
        }
    }

    func testDefaultExpandedAndCollapsedKeepAllQuotasAndActionsReachable() async throws {
        let application = NSApplication.shared
        XCTAssertNil(application.delegate)
        application.setActivationPolicy(.prohibited)
        application.finishLaunching()
        let env = ProcessInfo.processInfo.environment
        let dark = env["AISWITCHER_TEST_APPEARANCE"] != "light"
        let style: NSScroller.Style =
            env["AISWITCHER_TEST_SCROLLER"] == "legacy" ? .legacy : .overlay
        let language: AppLanguage = env["AISWITCHER_LANG"] == "zh-Hans" ? .chinese : .english
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let quotas = try XCTUnwrap(GoogleUsagePreview.accounts(stale: false)[0].usage.googleQuotas)
        let manager = isolatedAccountsManager(
            at: directory,
            antigravityCoordinator: AntigravityUsageCoordinator(query: {
                .init(quotas: quotas, sampledAt: Date())
            }), queryCurrentAntigravity: true, fetchUsage: { $0.usage })
        manager.installMockData()
        await manager.refreshAll()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let originalAccounts = try encoder.encode(manager.accounts)
        let originalProviders = manager.visibleProviders
        let originalSample = try XCTUnwrap(manager.currentAntigravityUsage.report).sampledAt
        let loc = LocalizationManager.shared
        let previous = loc.language
        loc.language = language
        defer { loc.language = previous }
        let expansion = Expansion()
        let owner = Owner()
        let host = MenuPanelHostingView(
            content: AnyView(
                Menu(manager: manager, loc: loc, expansion: expansion)
                    .environment(\.colorScheme, dark ? .dark : .light)),
            maximumSize: CGSize(width: 1720, height: 592), scrollerStyle: style,
            onSizeChange: owner.resize)
        let panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 600),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        owner.panel = panel
        panel.contentView = host
        defer {
            panel.contentView = nil
            owner.panel = nil
            panel.close()
        }
        var defaultHeight: CGFloat = 0
        var measurements: [[String: Any]] = []
        for (phase, expanded) in [("default", false), ("expanded", true), ("collapsed", false)] {
            expansion.value = expanded
            for height: CGFloat in [600, 1014, 1050] {
                owner.screen.size.height = height
                owner.bottomAnchor.toggle()
                host.constrain(to: CGSize(width: 1720, height: height - 8))
                owner.resize(host.measuredSize)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
                host.layoutSubtreeIfNeeded()
                host.constrain(to: CGSize(width: 1720, height: height - 8))
                owner.resize(host.measuredSize)
                host.layoutSubtreeIfNeeded()
                func scrolls(_ view: NSView) -> [MenuPanelScrollView] {
                    (view as? MenuPanelScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
                }
                let viewport = try XCTUnwrap(scrolls(host).first)
                let document = try XCTUnwrap(viewport.documentView)
                XCTAssertFalse(panel.isVisible)
                XCTAssertTrue(owner.screen.contains(panel.frame))
                XCTAssertEqual(document.bounds.width, 584, accuracy: 1)
                XCTAssertEqual(viewport.contentSize.width, 584, accuracy: 1)
                XCTAssertEqual(
                    host.bounds.height, min(640, height - 8), accuracy: 1)
                if phase == "default" { defaultHeight = document.bounds.height }
                if phase == "expanded" {
                    XCTAssertGreaterThan(document.bounds.height, defaultHeight + 100)
                }
                if phase == "collapsed" {
                    XCTAssertEqual(document.bounds.height, defaultHeight, accuracy: 1)
                }
                let offset = max(0, document.bounds.height - viewport.contentSize.height)
                for position in ["top", "middle", "bottom"] {
                    let progress: CGFloat = position == "top" ? 0 : (position == "bottom" ? 1 : 0.5)
                    viewport.contentView.scroll(
                        to: CGPoint(
                            x: 0,
                            y: offset * (document.isFlipped ? progress : 1 - progress)))
                    viewport.reflectScrolledClipView(viewport.contentView)
                    host.layoutSubtreeIfNeeded()
                    if position == "bottom", document.isFlipped {
                        XCTAssertEqual(
                            viewport.documentVisibleRect.maxY, document.bounds.maxY, accuracy: 1)
                    }
                    if height == 600 {
                        try capture(host, name: "\(phase)-\(position)")
                    }
                }

                measurements.append([
                    "phase": phase, "screenHeight": height,
                    "panelHeight": viewport.bounds.height, "documentHeight": document.bounds.height,
                    "clipWidth": viewport.contentSize.width, "documentWidth": document.bounds.width,
                ])
            }
        }
        XCTAssertEqual(try encoder.encode(manager.accounts), originalAccounts)
        XCTAssertEqual(manager.accounts.count, 4)
        XCTAssertEqual(manager.visibleProviders, originalProviders)
        XCTAssertEqual(manager.currentAntigravityUsage.report?.sampledAt, originalSample)
        XCTAssertEqual(manager.currentAntigravityUsage.report?.quotas, quotas)
        if let output = env["AISWITCHER_UI_EVIDENCE"] {
            try JSONSerialization.data(
                withJSONObject: measurements, options: [.prettyPrinted, .sortedKeys]
            )
            .write(to: URL(fileURLWithPath: output).appendingPathComponent("disclosure-sizes.json"))
        }
    }

    private func capture(_ view: NSView, name: String) throws {
        guard let output = ProcessInfo.processInfo.environment["AISWITCHER_UI_EVIDENCE"] else {
            return
        }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".png"))
    }
}
