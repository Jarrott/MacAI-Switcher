import AppKit
import SwiftUI
import XCTest

@testable import AISwitcher

/// Production host attached to a never-ordered native panel. Synthetic fixtures have no credentials.
@MainActor
final class MenuNativeTestHost {
    let panel: NSPanel
    let host: MenuPanelHostingView
    let browser: MenuAccountBrowserState
    var screen: CGRect
    var callbacks = 0

    init(
        manager: AccountsManager, height: CGFloat = 600, width: CGFloat = 1440,
        style: NSScroller.Style = .overlay,
        browser: MenuAccountBrowserState = MenuAccountBrowserState(),
        solid: Bool = true
    ) {
        self.browser = browser
        screen = CGRect(x: -1440, y: -200, width: width, height: height)
        panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered,
            defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = .clear
        panel.hasShadow = false
        host = MenuPanelHostingView(
            content: AnyView(
                MenuContentView(
                    accounts: manager,
                    loc: LocalizationManager.shared, onQuit: {}, solidBackground: solid,
                    browser: browser
                )
                .environment(\.locale, LocalizationManager.shared.locale)),
            maximumSize: CGSize(width: width - 8, height: height - 8), scrollerStyle: style,
            onSizeChange: { _ in })
        panel.contentView = host
    }

    /// Yield native layout, then repeat placement until SwiftUI geometry and native gutter settle.
    func settle() async throws {
        host.constrain(to: CGSize(width: screen.width - 8, height: screen.height - 8))
        for _ in 0..<12 {
            host.layoutSubtreeIfNeeded()
            if host.measuredSize.width > 0 {
                panel.setFrame(
                    MenuPanelLayout.frame(
                        content: host.measuredSize,
                        anchor: CGRect(x: screen.maxX - 24, y: screen.maxY, width: 24, height: 24),
                        visibleFrame: screen), display: false)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
    }

    func scrollViews() -> [MenuPanelScrollView] {
        func collect(_ view: NSView) -> [MenuPanelScrollView] {
            (view as? MenuPanelScrollView).map { [$0] } ?? view.subviews.flatMap(collect)
        }
        return collect(host)
    }
    func close() {
        panel.contentView = nil
        panel.close()
    }

    func capture(_ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["AISWITCHER_UI_EVIDENCE"] else {
            return
        }
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(
                to: URL(fileURLWithPath: path).appendingPathComponent(
                    (name.hasPrefix("en-") || name.hasPrefix("zh-Hans-")
                        ? name : LocalizationManager.shared.language.rawValue + "-" + name) + ".png"
                ))
    }
}

/// Encoded synthetic persistence exercises the actual manager projection without real user stores.
@MainActor
func multiAccountFixture(
    at directory: URL, count: Int, only provider: Provider? = nil,
    cli: Bool = true, longNames: Bool = false,
    fetchUsage: @escaping @Sendable (Account) async throws -> Usage = { $0.usage }
) async throws -> AccountsManager {
    struct Snapshot: Encodable {
        let accounts: [Account]
        let activeIDs: [String: UUID]
        let providerOrder = ["codex", "claude", "gemini"]
    }
    let samples = AccountPreviewFixtures.accounts()
    let google = GoogleUsagePreview.accounts(stale: true)[0]
    let accounts: [Account] = (0..<count).map { index in
        let chosen = provider ?? [.codex, .claude, .gemini][index % 3]
        var result = Account(
            provider: chosen,
            label: longNames
                ? "相同前缀 · Workspace with an unusually long bilingual name 测试账号 \(index + 1)"
                : "Workspace \(index + 1)",
            email: "sample\(index + 1)@example.invalid", plan: .pro,
            accountID: chosen == .gemini && index % 2 == 0
                ? AntigravityUsageStore.accountID(forEmail: "sample\(index)@example.invalid")
                : "fixture-\(index)",
            credentialSnapshot: nil)
        result.usage =
            chosen == .gemini
            ? (index % 2 == 0 ? google.usage : .empty)
            : samples[index % 3].usage
        return result
    }
    var active: [String: UUID] = [:]
    for account in accounts where !AntigravityUsageStore.isAntigravityAccountID(account.accountID) {
        if active[account.provider.rawValue] == nil {
            active[account.provider.rawValue] = account.id
        }
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("accounts.json")
    try JSONEncoder().encode(Snapshot(accounts: accounts, activeIDs: active)).write(to: url)
    let quotas = try XCTUnwrap(google.usage.googleQuotas)
    let manager = isolatedAccountsManager(
        at: directory, persistenceURL: url,
        antigravityCoordinator: AntigravityUsageCoordinator(query: {
            .init(quotas: quotas, sampledAt: Date(timeIntervalSince1970: 1_797_000_000))
        }), queryCurrentAntigravity: cli, fetchUsage: fetchUsage)
    manager.loadForPreview()
    if cli { await manager.refreshAll() }
    return manager
}
