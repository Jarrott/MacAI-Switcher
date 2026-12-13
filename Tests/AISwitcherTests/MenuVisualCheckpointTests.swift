import AppKit
import SwiftUI
import XCTest

@testable import AISwitcher

/// Real native viewport images at one pixel per point; never orders a window or injects input.
/// Geometry follows the production callback, not repeated test-driven frame corrections.
@MainActor
final class MenuVisualCheckpointTests: XCTestCase {
    @MainActor private final class Host {
        let panel: NSPanel
        let host: MenuPanelHostingView
        let browser = MenuAccountBrowserState()
        var measurements: [[String: Any]] = []

        init(manager: AccountsManager, style: NSScroller.Style) {
            let panel = NSPanel(
                contentRect: CGRect(x: 0, y: 0, width: 400, height: 200),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.appearance = NSAppearance(named: .darkAqua)
            self.panel = panel
            host = MenuPanelHostingView(
                content: AnyView(
                    MenuContentView(
                        accounts: manager, loc: .shared, onQuit: {}, solidBackground: true,
                        browser: browser)),
                maximumSize: CGSize(width: 1432, height: 592), scrollerStyle: style
            ) { size in
                panel.setContentSize(size)
            }
            panel.contentView = host
            host.layoutSubtreeIfNeeded()
            panel.setContentSize(host.measuredSize)
        }

        /// Observe automatic size convergence without forcing the native frame after initialization.
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            let size = host.measuredSize
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(size, host.measuredSize)
            XCTAssertFalse(panel.isVisible)
            XCTAssertFalse(panel.isKeyWindow)
        }

        func scroll() throws -> MenuPanelScrollView {
            func find(_ view: NSView) -> [MenuPanelScrollView] {
                (view as? MenuPanelScrollView).map { [$0] } ?? view.subviews.flatMap(find)
            }
            let found = find(host)
            XCTAssertEqual(found.count, 1)
            return try XCTUnwrap(found.first)
        }

        /// Cache AppKit display directly into a 1x bitmap. No image resizing or composited mock UI.
        func capture(_ name: String) throws {
            let scroll = try scroll()
            let frame = scroll.convert(scroll.bounds, to: host)
            let header = host.isFlipped ? frame.minY : host.bounds.height - frame.maxY
            measurements.append([
                "case": name, "width": host.bounds.width, "height": host.bounds.height,
                "header": header, "viewport": frame.height,
                "document": scroll.documentView!.bounds.height, "scale": 1,
            ])
            XCTAssertFalse(scroll.hasHorizontalScroller)
            XCTAssertEqual(scroll.documentView!.bounds.width, scroll.contentSize.width, accuracy: 1)
            XCTAssertLessThanOrEqual(host.bounds.height, 592.5)
            guard let path = ProcessInfo.processInfo.environment["AISWITCHER_UI_EVIDENCE"] else {
                return
            }
            let bitmap = try XCTUnwrap(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: Int(ceil(host.bounds.width)),
                    pixelsHigh: Int(ceil(host.bounds.height)),
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = host.bounds.size
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let output = URL(fileURLWithPath: path)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: output.appendingPathComponent(name + ".png"))
            try JSONSerialization.data(
                withJSONObject: measurements, options: [.prettyPrinted, .sortedKeys]
            )
            .write(to: output.appendingPathComponent(name + "-geometry.json"))
        }

        func close() {
            panel.contentView = nil
            panel.close()
        }
    }

    /// Four distinct preview accounts match the earlier visual reference; every transport is synthetic.
    func testBrandCardsAtRealViewportScale() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.finishLaunching()
        let language: AppLanguage =
            ProcessInfo.processInfo.environment["AISWITCHER_LANG"] == "zh-Hans"
            ? .chinese : .english
        let style: NSScroller.Style =
            ProcessInfo.processInfo.environment["AISWITCHER_TEST_SCROLLER"] == "legacy"
            ? .legacy : .overlay
        LocalizationManager.shared.language = language
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let prefix = "\(language.rawValue)-\(style.rawValue)"
        let manager = try await visualReferenceManager(at: base.appendingPathComponent("four"))
        let h = Host(manager: manager, style: style)
        defer { h.close() }
        try await h.settle()
        try h.capture(prefix + "-4-top")
        let header = try XCTUnwrap(h.measurements.first?["header"] as? CGFloat)
        XCTAssertLessThanOrEqual(
            header, 132, "Equal 37 pt tabs plus visible trial metadata must keep navigation bounded"
        )
        h.browser.locateCLI()
        try await h.settle()
        try h.capture(prefix + "-4-bottom-cli")
        h.browser.locateAccount(manager.accounts[1].id, manager: manager)
        h.browser.toggleDetails(manager.accounts[1].id)
        try await h.settle()
        try h.capture(prefix + "-4-detail")
        for count in [12, 30] {
            let many = try await multiAccountFixture(
                at: base.appendingPathComponent("many-\(count)"), count: count)
            let m = Host(manager: many, style: style)
            defer { m.close() }
            try await m.settle()
            if count == 12 {
                m.browser.provider = .claude
                try await m.settle()
            }
            try m.capture(prefix + "-\(count)-top")
            m.browser.locateCLI()
            try await m.settle()
            try m.capture(prefix + "-\(count)-bottom")
        }
        let errors = try await visualReferenceManager(
            at: base.appendingPathComponent("errors"), errors: true)
        let e = Host(manager: errors, style: style)
        defer { e.close() }
        try await e.settle()
        try e.capture(prefix + "-errors-top")
        e.browser.toggleDetails(errors.accounts[0].id)
        try await e.settle()
        try e.capture(prefix + "-errors-detail")
        let long = try await multiAccountFixture(
            at: base.appendingPathComponent("long"), count: 4, longNames: true)
        let l = Host(manager: long, style: style)
        defer { l.close() }
        try await l.settle()
        try l.capture(prefix + "-long")
        let googleID = try XCTUnwrap(long.accounts.first { $0.provider == .gemini }?.id)
        l.browser.locateAccount(googleID, manager: long)
        l.browser.toggleDetails(googleID)
        try await l.settle()
        try l.capture(prefix + "-google-bound-detail")
        l.browser.toggleDetails(googleID)
        l.browser.provider = nil
        l.host.constrain(to: CGSize(width: 292, height: 592))
        try await l.settle()
        try l.capture(prefix + "-narrow")
        l.browser.query = "no match"
        try await l.settle()
        try l.capture(prefix + "-no-match")
    }
}

/// Shared comparison fixture; only the native-host wrapper differs for the old r5 scroll API.
@MainActor
func visualReferenceManager(at base: URL, errors: Bool = false, meterReference: Bool = false)
    async throws -> AccountsManager
{
    struct Snapshot: Encodable {
        let accounts: [Account]
        let activeIDs: [String: UUID]
        let providerOrder = ["codex", "claude", "gemini"]
    }
    let sampleTime = Date(timeIntervalSince1970: 1_797_072_000)
    var accounts = AccountPreviewFixtures.accounts()
    if meterReference {
        accounts[1].usage.sevenDay = UsageWindow(
            usedFraction: 0.31,
            resetsAt: ISO8601DateFormatter().date(from: "2026-12-19T12:00:00Z"))
    }
    for i in accounts.indices { accounts[i].usage.fetchedAt = sampleTime }
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let file = base.appendingPathComponent("accounts.json")
    try JSONEncoder().encode(
        Snapshot(
            accounts: accounts,
            activeIDs: [
                "codex": accounts[0].id, "claude": accounts[2].id, "gemini": accounts[3].id,
            ])
    )
    .write(to: file)
    let quotas = try XCTUnwrap(GoogleUsagePreview.accounts(stale: false)[0].usage.googleQuotas)
    let manager = isolatedAccountsManager(
        at: base, persistenceURL: file,
        antigravityCoordinator: AntigravityUsageCoordinator(query: {
            .init(quotas: quotas, sampledAt: sampleTime)
        }),
        queryCurrentAntigravity: true,
        fetchUsage: { account in
            if errors { throw UsageService.FetchError.noCredentials }
            return account.usage
        })
    manager.loadForPreview()
    await manager.refreshAll()
    return manager
}
