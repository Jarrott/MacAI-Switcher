import AppKit
import SwiftUI
import XCTest

@testable import AISwitcher

/// Callback-driven coverage adapted from the independent Spec probe; original evidence is unchanged.
/// The panel is never ordered and no repeated polling forces its dimensions after initialization.
@MainActor
final class MenuAutomaticSizingTests: XCTestCase {
    @MainActor private final class Host {
        let panel: NSPanel
        let host: MenuPanelHostingView
        let browser = MenuAccountBrowserState()
        @MainActor final class Trace {
            var sizes: [CGSize] = []
            var screen: CGRect
            init(_ screen: CGRect) { self.screen = screen }
        }
        let trace: Trace

        /// Mirror production size-callback placement, with one initial frame before presentation.
        init(manager: AccountsManager, height: CGFloat, style: NSScroller.Style) {
            browser.layout = .single
            trace = Trace(CGRect(x: -1440, y: -200, width: 1440, height: height))
            let panel = NSPanel(
                contentRect: CGRect(x: 0, y: 0, width: 400, height: 200),
                styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            self.panel = panel
            let trace = self.trace
            host = MenuPanelHostingView(
                content: AnyView(
                    MenuContentView(
                        accounts: manager, loc: .shared,
                        onQuit: {}, solidBackground: true, browser: browser
                    )
                    .environment(\.locale, LocalizationManager.shared.locale)),
                maximumSize: CGSize(width: 1432, height: height - 8), scrollerStyle: style
            ) { size in
                trace.sizes.append(size)
                panel.setFrame(
                    MenuPanelLayout.frame(
                        content: size,
                        anchor: CGRect(
                            x: trace.screen.maxX - 24, y: trace.screen.maxY, width: 24, height: 24),
                        visibleFrame: trace.screen), display: false)
            }
            panel.contentView = host
            host.layoutSubtreeIfNeeded()
            panel.setFrame(
                MenuPanelLayout.frame(
                    content: host.measuredSize,
                    anchor: CGRect(x: -24, y: trace.screen.maxY, width: 24, height: 24),
                    visibleFrame: trace.screen), display: false)
        }

        /// Observe geometry and callback stability after 350 + 150 ms, without setting any frame.
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            let size = host.measuredSize
            let count = trace.sizes.count
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(
                host.measuredSize, size, "Natural size must converge via its own callback")
            XCTAssertEqual(trace.sizes.count, count, "No ongoing size feedback loop")
            XCTAssertGreaterThan(count, 0)
            // AppKit aligns fractional SwiftUI extents to native backing pixels (observed 0.25–0.5 pt).
            // Keep exact time stability above; only the native frame comparison allows one pixel.
            let pixel = 1 / max(1, panel.backingScaleFactor)
            XCTAssertEqual(panel.frame.width, size.width, accuracy: pixel)
            XCTAssertEqual(panel.frame.height, size.height, accuracy: pixel)
            XCTAssertEqual(host.bounds.width, size.width, accuracy: pixel)
            XCTAssertEqual(host.bounds.height, size.height, accuracy: pixel)
            XCTAssertFalse(panel.isVisible)
            XCTAssertFalse(panel.isKeyWindow)
        }

        func scrolls() -> [MenuPanelScrollView] {
            func collect(_ view: NSView) -> [MenuPanelScrollView] {
                (view as? MenuPanelScrollView).map { [$0] } ?? view.subviews.flatMap(collect)
            }
            return collect(host)
        }
        func capture(_ name: String) throws {
            guard let path = ProcessInfo.processInfo.environment["AISWITCHER_UI_EVIDENCE"] else {
                return
            }
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
        }
        func close() {
            panel.contentView = nil
            panel.close()
        }
    }

    /// Preserve inline single-column growth coverage; grid focus is covered by FrostMenuTests.
    /// Run each language/style in its own process so its first host observes native preference loading.
    func testCallbackDrivenProjectionAndScreenTransitions() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.finishLaunching()
        XCTAssertNil(NSApplication.shared.delegate)
        let language: AppLanguage =
            ProcessInfo.processInfo.environment["AISWITCHER_LANG"] == "zh-Hans"
            ? .chinese : .english
        let style: NSScroller.Style =
            ProcessInfo.processInfo.environment["AISWITCHER_TEST_SCROLLER"] == "legacy"
            ? .legacy : .overlay
        let loc = LocalizationManager.shared
        let old = loc.language
        loc.language = language
        defer { loc.language = old }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        var measurements: [[String: Any]] = []
        for height: CGFloat in [600, 1014] {
            let manager = try await multiAccountFixture(
                at: base.appendingPathComponent("mixed-\(height)"), count: 30)
            let h = Host(manager: manager, height: height, style: style)
            defer { h.close() }
            let prefix = "callback-\(language.rawValue)-\(style.rawValue)-h\(Int(height))"
            func record(_ phase: String) throws {
                let scroll = try XCTUnwrap(h.scrolls().first)
                let document = try XCTUnwrap(scroll.documentView)
                let frame = scroll.convert(scroll.bounds, to: h.host)
                XCTAssertEqual(h.scrolls().count, 1)
                XCTAssertFalse(scroll.hasHorizontalScroller)
                XCTAssertEqual(scroll.documentVisibleRect.minX, 0, accuracy: 1)
                XCTAssertEqual(document.bounds.width, scroll.contentSize.width, accuracy: 1)
                XCTAssertGreaterThan(frame.minY, 0)
                XCTAssertLessThan(frame.maxY, h.host.bounds.height)
                XCTAssertLessThanOrEqual(h.host.bounds.height, min(height - 8, 640) + 0.5)
                XCTAssertEqual(scroll.scrollerStyle, style)
                XCTAssertTrue(h.trace.screen.insetBy(dx: 3, dy: 3).contains(h.panel.frame))
                measurements.append([
                    "phase": prefix + "-" + phase, "panelWidth": h.host.bounds.width,
                    "panelHeight": h.host.bounds.height, "documentHeight": document.bounds.height,
                    "clipWidth": scroll.contentSize.width, "clipHeight": scroll.contentSize.height,
                    "sizeCallbacks": h.trace.sizes.count,
                ])
                try h.capture(prefix + "-" + phase)
            }
            try await h.settle()
            try record("top")
            let scroll = try XCTUnwrap(h.scrolls().first)
            let fixedViewport = scroll.convert(scroll.bounds, to: h.host)
            h.browser.locateCLI()
            try await h.settle()
            XCTAssertEqual(
                scroll.documentVisibleRect.maxY, scroll.documentView!.bounds.maxY, accuracy: 2)
            XCTAssertEqual(scroll.convert(scroll.bounds, to: h.host), fixedViewport)
            NotificationCenter.default.post(
                name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
            try await h.settle()
            let target = manager.accounts[12].id
            h.browser.locateAccount(target, manager: manager)
            try await h.settle()
            let collapsed = scroll.documentView!.bounds.height
            h.browser.toggleDetails(target)
            try await h.settle()
            XCTAssertGreaterThan(scroll.documentView!.bounds.height, collapsed)
            try record("detail")
            h.browser.toggleDetails(target)
            try await h.settle()
            XCTAssertEqual(scroll.documentView!.bounds.height, collapsed, accuracy: 1)
            h.browser.query = "impossible_match"
            try await h.settle()
            XCTAssertNil(h.browser.expandedAccountID)
            h.browser.locateCLI()
            try await h.settle()
            XCTAssertEqual(
                scroll.documentVisibleRect.maxY, scroll.documentView!.bounds.maxY, accuracy: 2)
            try record("no-match-cli")
            h.browser.query = ""
            h.browser.provider = nil
            try await h.settle()
            XCTAssertEqual(scroll.documentVisibleRect.minY, 0, accuracy: 1)
            h.trace.screen.size.width = 300
            h.host.constrain(to: CGSize(width: 292, height: height - 8))
            try await h.settle()
            try record("narrow")
        }
        let manager = try await multiAccountFixture(
            at: base.appendingPathComponent("short"), count: 2, cli: false)
        let h = Host(manager: manager, height: 600, style: style)
        defer { h.close() }
        try await h.settle()
        XCTAssertLessThan(h.host.bounds.height, 592)
        let height = h.host.bounds.height
        let callbacks = h.trace.sizes.count
        let scroll = try XCTUnwrap(h.scrolls().first)
        let documentHeight = scroll.documentView!.bounds.height
        h.browser.toggleDetails(manager.accounts[0].id)
        try await h.settle()
        XCTAssertGreaterThan(scroll.documentView!.bounds.height, documentHeight)
        XCTAssertGreaterThan(h.host.bounds.height, height)
        XCTAssertGreaterThan(
            h.trace.sizes.count, callbacks,
            "Expanded natural height must reach the panel through the callback")
        h.browser.query = "no match"
        try await h.settle()
        XCTAssertLessThan(h.host.bounds.height, height)
        XCTAssertLessThanOrEqual(scroll.documentView!.bounds.height, scroll.contentSize.height + 1)
        h.browser.query = ""
        try await h.settle()
        XCTAssertEqual(h.host.bounds.height, height, accuracy: 1)
        if let path = ProcessInfo.processInfo.environment["AISWITCHER_UI_EVIDENCE"] {
            try JSONSerialization.data(
                withJSONObject: measurements, options: [.prettyPrinted, .sortedKeys]
            )
            .write(
                to: URL(fileURLWithPath: path).appendingPathComponent(
                    "callback-\(language.rawValue)-\(style.rawValue).json"))
        }
    }

    private actor QueryGate {
        var continuation: CheckedContinuation<Void, Never>?
        func wait() async { await withCheckedContinuation { continuation = $0 } }
        var started: Bool { continuation != nil }
        func release() {
            continuation?.resume()
            continuation = nil
        }
    }

    /// Initial loading and a real injected CLI completion must enlarge the document and notify its owner.
    func testLoadingCompletionChangesDocumentAndCallsPanelSizeHandler() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.finishLaunching()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let gate = QueryGate()
        let quotas = try XCTUnwrap(GoogleUsagePreview.accounts(stale: false)[0].usage.googleQuotas)
        let manager = isolatedAccountsManager(
            at: base,
            antigravityCoordinator: AntigravityUsageCoordinator(query: {
                await gate.wait()
                return .init(quotas: quotas, sampledAt: Date())
            }), queryCurrentAntigravity: true)
        let style: NSScroller.Style =
            ProcessInfo.processInfo.environment["AISWITCHER_TEST_SCROLLER"] == "legacy"
            ? .legacy : .overlay
        let h = Host(manager: manager, height: 600, style: style)
        defer { h.close() }
        try await h.settle()
        let refresh = Task { await manager.refreshAll() }
        for _ in 0..<100 where !(await gate.started) { await Task.yield() }
        let started = await gate.started
        XCTAssertTrue(started)
        try await h.settle()
        let scroll = try XCTUnwrap(h.scrolls().first)
        let loadingDocument = scroll.documentView!.bounds.height
        let callbacks = h.trace.sizes.count
        await gate.release()
        await refresh.value
        try await h.settle()
        XCTAssertEqual(manager.currentAntigravityUsage.report?.quotas.count, 4)
        XCTAssertGreaterThan(scroll.documentView!.bounds.height, loadingDocument)
        XCTAssertGreaterThan(h.trace.sizes.count, callbacks)
        XCTAssertLessThanOrEqual(h.host.bounds.height, 592)
    }
}
