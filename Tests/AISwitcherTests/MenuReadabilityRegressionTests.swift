import AppKit
import SwiftUI
import XCTest

@testable import AISwitcher

/// Native first-instance panel/scroll/hosting reproduction, never ordered or activated.
/// Local bitmap composition exposes backdrop leakage; this is not WindowServer capture.
@MainActor
final class MenuReadabilityRegressionTests: XCTestCase {
    private struct Snapshot: Encodable {
        let accounts: [Account]
        let activeIDs: [String: UUID]
        let providerOrder: [String]
    }

    private func manager(at directory: URL) async throws -> AccountsManager {
        let quotas = GoogleUsagePreview.accounts(stale: false)[0].usage.googleQuotas!
        var accounts = Array(AccountPreviewFixtures.accounts().prefix(3))
        var saved = GoogleUsagePreview.accounts(stale: true)[0]
        saved.usage.googleQuotas = nil
        accounts.append(saved)
        let url = directory.appendingPathComponent("accounts.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(
            Snapshot(
                accounts: accounts,
                activeIDs: [
                    "codex": accounts[0].id, "claude": accounts[2].id,
                    "gemini": accounts[3].id,
                ],
                providerOrder: ["codex", "claude", "gemini"])
        ).write(to: url)
        let manager = isolatedAccountsManager(
            at: directory, persistenceURL: url,
            antigravityCoordinator: AntigravityUsageCoordinator(query: {
                .init(quotas: quotas, sampledAt: Date())
            }), queryCurrentAntigravity: true, fetchUsage: { $0.usage })
        manager.loadForPreview()
        await manager.refreshAll()
        XCTAssertEqual(manager.accounts.count, 4)
        XCTAssertEqual(manager.currentAntigravityUsage.report?.quotas.count, 4)
        return manager
    }

    func testNativeMenuIsolatesAdversarialBackdrop() async throws {
        let application = NSApplication.shared
        XCTAssertNil(application.delegate)
        application.setActivationPolicy(.prohibited)
        application.finishLaunching()
        let env = ProcessInfo.processInfo.environment
        let language: AppLanguage = env["AISWITCHER_LANG"] == "zh-Hans" ? .chinese : .english
        let dark = env["AISWITCHER_TEST_APPEARANCE"] != "light"
        let style: NSScroller.Style =
            env["AISWITCHER_TEST_SCROLLER"] == "legacy" ? .legacy : .overlay
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = try await manager(at: directory)
        let loc = LocalizationManager.shared
        let old = loc.language
        loc.language = language
        defer { loc.language = old }
        var measurements: [[String: Any]] = []
        for solid in [false, true] {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 600),
                styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let host = MenuPanelHostingView(
                content: AnyView(
                    MenuContentView(accounts: manager, loc: loc, onQuit: {}, solidBackground: solid)
                        .environment(\.locale, loc.locale)
                        .environment(\.colorScheme, dark ? .dark : .light)),
                maximumSize: CGSize(width: 1440, height: 592), scrollerStyle: style,
                onSizeChange: { _ in })
            panel.contentView = host
            defer {
                panel.contentView = nil
                panel.close()
            }
            panel.setContentSize(CGSize(width: host.measuredSize.width, height: 592))
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            host.layoutSubtreeIfNeeded()
            panel.setContentSize(CGSize(width: host.measuredSize.width, height: 592))
            host.layoutSubtreeIfNeeded()
            XCTAssertFalse(panel.isVisible)
            func scrolls(_ view: NSView) -> [MenuPanelScrollView] {
                (view as? MenuPanelScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
            }
            let viewport = try XCTUnwrap(scrolls(host).first)
            let document = try XCTUnwrap(viewport.documentView)
            let prefix =
                "\(language.rawValue)-\(dark ? "dark" : "light")-\(style.rawValue)-\(solid ? "control" : "live")"
            var effects: [[String: Any]] = []
            func visit(_ view: NSView) {
                if let effect = view as? NSVisualEffectView {
                    effects.append([
                        "alpha": effect.alphaValue, "width": effect.bounds.width,
                        "height": effect.bounds.height, "state": effect.state.rawValue,
                        "material": effect.material.rawValue,
                    ])
                }
                view.subviews.forEach(visit)
            }
            visit(host)
            for bottom in [false, true] {
                let offset = max(0, document.bounds.height - viewport.contentSize.height)
                let y = document.isFlipped == bottom ? offset : 0
                viewport.contentView.scroll(to: CGPoint(x: 0, y: y))
                viewport.reflectScrolledClipView(viewport.contentView)
                host.layoutSubtreeIfNeeded()
                let rendered = try XCTUnwrap(
                    host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rendered)
                let a = try composite(rendered, inverse: false)
                let b = try composite(rendered, inverse: true)
                let influence = difference(a, b)
                try save(a, name: prefix + (bottom ? "-bottom" : "-top") + "-checker.png")
                try save(b, name: prefix + (bottom ? "-bottom" : "-top") + "-inverse.png")
                measurements.append([
                    "case": prefix, "bottom": bottom,
                    "backdropMeanRGBDifference": influence,
                    "documentHeight": document.bounds.height,
                    "documentWidth": document.bounds.width, "clipWidth": viewport.contentSize.width,
                    "effectViews": effects, "windowOpaque": panel.isOpaque,
                    "scrollDrawsBackground": viewport.drawsBackground,
                ])
                XCTAssertLessThan(
                    influence, 0.01,
                    "\(prefix): changing high-contrast text/checker backdrop must not alter foreground menu readability"
                )
                XCTAssertLessThanOrEqual(document.bounds.width, viewport.contentSize.width + 1)
            }
        }
        if let output = env["AISWITCHER_UI_EVIDENCE"] {
            let data = try JSONSerialization.data(
                withJSONObject: measurements, options: [.prettyPrinted, .sortedKeys])
            try data.write(
                to: URL(fileURLWithPath: output).appendingPathComponent(
                    "\(language.rawValue)-\(dark ? "dark" : "light")-\(style.rawValue)-composition.json"
                ))
        }
    }

    /// Generated local fixture only; no user screenshot is edited or used as a backdrop.
    private func composite(_ foreground: NSBitmapImageRep, inverse: Bool) throws -> NSBitmapImageRep
    {
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: foreground.pixelsWide,
                pixelsHigh: foreground.pixelsHigh,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let size = CGSize(width: bitmap.pixelsWide, height: bitmap.pixelsHigh)
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        defer { NSGraphicsContext.restoreGraphicsState() }
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 48) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 48) {
                let light = ((x / 48 + y / 48) % 2 == 0) != inverse
                (light ? NSColor.white : NSColor.black).setFill()
                NSRect(x: x, y: y, width: 48, height: 48).fill()
            }
        }
        for y in stride(from: 12, to: bitmap.pixelsHigh, by: 86) {
            ("BACKGROUND TEXT 12345" as NSString).draw(
                at: CGPoint(x: 15, y: y),
                withAttributes: [
                    .font: NSFont.boldSystemFont(ofSize: 22),
                    .foregroundColor: inverse ? NSColor.red : NSColor.blue,
                ])
        }
        let image = NSImage(size: size)
        image.addRepresentation(foreground)
        image.draw(
            in: CGRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1)
        return bitmap
    }

    private func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Double {
        var total = 0.0
        var count = 0
        for y in stride(from: 32, to: a.pixelsHigh - 32, by: 4) {
            for x in stride(from: 32, to: a.pixelsWide - 32, by: 4) {
                let left = a.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                let right = b.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                total +=
                    abs(left.redComponent - right.redComponent)
                    + abs(left.greenComponent - right.greenComponent)
                    + abs(left.blueComponent - right.blueComponent)
                count += 3
            }
        }
        return total / Double(count)
    }

    private func save(_ bitmap: NSBitmapImageRep, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["AISWITCHER_UI_EVIDENCE"] else {
            return
        }
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name))
    }
}
