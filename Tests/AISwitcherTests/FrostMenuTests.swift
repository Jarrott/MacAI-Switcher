import AppKit
import CoreImage
import SwiftUI
import XCTest

@testable import AISwitcher

/// Callback-driven production menu host. Never orders a window, accesses live accounts or injects input.
@MainActor
final class FrostMenuHost {
    let panel: NSPanel
    let host: MenuPanelHostingView
    let browser: MenuAccountBrowserState
    @MainActor final class Trace { var sizes: [CGSize] = [] }
    let trace = Trace()

    /// Build a hidden native panel with synthetic manager data and a single production size callback.
    init(
        manager: AccountsManager, dark: Bool, style: NSScroller.Style = .overlay,
        height: CGFloat = 600, width: CGFloat = 1432,
        browser: MenuAccountBrowserState = MenuAccountBrowserState()
    ) {
        self.browser = browser
        let panel = NSPanel(
            contentRect: CGRect(x: -1000, y: 0, width: 584, height: 200),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        self.panel = panel
        let trace = self.trace
        host = MenuPanelHostingView(
            content: AnyView(
                MenuContentView(
                    accounts: manager, loc: .shared, onQuit: {},
                    solidBackground: true, browser: browser
                )
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.locale, LocalizationManager.shared.locale)),
            maximumSize: CGSize(width: width, height: height - 8), scrollerStyle: style
        ) { size in
            trace.sizes.append(size)
            panel.setFrame(
                MenuPanelLayout.frame(
                    content: size,
                    anchor: CGRect(x: -24, y: height - 200, width: 24, height: 24),
                    visibleFrame: CGRect(x: -width - 8, y: -200, width: width + 8, height: height)),
                display: false)
        }
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        panel.setContentSize(host.measuredSize)
    }

    /// Observe convergence without forcing frame corrections after initial attachment.
    func settle() async throws {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(350))
        let size = host.measuredSize
        let count = trace.sizes.count
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(size, host.measuredSize)
        XCTAssertEqual(count, trace.sizes.count)
        XCTAssertGreaterThan(count, 0)
        XCTAssertEqual(panel.frame.width, size.width, accuracy: 1)
        XCTAssertEqual(panel.frame.height, size.height, accuracy: 1)
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.isKeyWindow)
        XCTAssertEqual(panel.alphaValue, 1)
    }

    func descendants<T: NSView>(_ type: T.Type) -> [T] {
        func visit(_ v: NSView) -> [T] { (v as? T).map { [$0] } ?? v.subviews.flatMap(visit) }
        return visit(host)
    }

    /// Save actual AppKit display at one pixel per point, with separate geometry evidence.
    func capture(
        _ name: String, material: String = "opaque fallback: hidden host cannot sample WindowServer"
    ) throws {
        let scroll = try XCTUnwrap(descendants(MenuPanelScrollView.self).first)
        XCTAssertEqual(descendants(MenuPanelScrollView.self).count, 1)
        XCTAssertFalse(scroll.hasHorizontalScroller)
        XCTAssertEqual(scroll.contentSize.width, scroll.documentView!.bounds.width, accuracy: 1)
        XCTAssertEqual(scroll.documentVisibleRect.minX, 0, accuracy: 1)
        let frame = scroll.convert(scroll.bounds, to: host)
        XCTAssertGreaterThan(frame.minY, 0)
        XCTAssertLessThan(frame.maxY, host.bounds.height)
        guard let path = ProcessInfo.processInfo.environment["AISWITCHER_UI_EVIDENCE"] else {
            return
        }
        let output = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(ceil(host.bounds.width)), pixelsHigh: Int(ceil(host.bounds.height)),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            .write(to: output.appendingPathComponent(name + ".png"))
        try JSONSerialization.data(
            withJSONObject: [
                "name": name, "syntheticAccounts": true, "scale": 1, "windowOrdered": false,
                "material": material,
                "width": host.bounds.width, "height": host.bounds.height,
                "header": host.isFlipped ? frame.minY : host.bounds.height - frame.maxY,
                "viewport": frame.height, "document": scroll.documentView!.bounds.height,
                "callbacks": trace.sizes.count,
            ], options: [.prettyPrinted, .sortedKeys]
        )
        .write(to: output.appendingPathComponent(name + ".json"))
    }

    func close() {
        panel.contentView = nil
        panel.close()
    }

    /// Test-only reference: blur synthetic colored/text artwork, behind unchanged production content.
    /// This does not change production material code or claim a WindowServer capture.
    func installBlurredReference(dark: Bool) throws {
        let material = try XCTUnwrap(descendants(MenuMaterialView.self).first)
        let size = material.bounds.size
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(ceil(size.width)), pixelsHigh: Int(ceil(size.height)),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let graphics = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        NSGradient(colors: [.systemBlue, .systemPink, .systemTeal])!.draw(
            in: CGRect(origin: .zero, size: size), angle: 35)
        for y in stride(from: 0, to: Int(size.height), by: 18) {
            let text = "SYNTHETIC BACKGROUND 0123456789 — dense text"
            (text as NSString).draw(
                at: CGPoint(x: 0, y: y),
                withAttributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 13, weight: .bold),
                    .foregroundColor: y % 36 == 0 ? NSColor.black : NSColor.white,
                ])
        }
        NSGraphicsContext.restoreGraphicsState()
        let original = try XCTUnwrap(bitmap.cgImage)
        let source = CIImage(cgImage: original)
        let blurred = source.clampedToExtent().applyingFilter(
            "CIGaussianBlur", parameters: ["inputRadius": 24]
        ).cropped(to: source.extent)
        let result = try XCTUnwrap(
            CIContext(options: [.useSoftwareRenderer: true]).createCGImage(
                blurred, from: source.extent))
        let backdrop = NSImageView(frame: material.bounds)
        backdrop.image = NSImage(cgImage: result, size: size)
        backdrop.imageScaling = .scaleAxesIndependently
        backdrop.autoresizingMask = [.width, .height]
        material.addSubview(backdrop)
        let mist = NSView(frame: material.bounds)
        mist.wantsLayer = true
        mist.layer?.backgroundColor =
            (dark ? NSColor.black : NSColor.white).withAlphaComponent(dark ? 0.70 : 0.78).cgColor
        mist.autoresizingMask = [.width, .height]
        material.addSubview(mist)
        if let path = ProcessInfo.processInfo.environment["AISWITCHER_UI_EVIDENCE"] {
            let output = URL(fileURLWithPath: path)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(
                to: output.appendingPathComponent("controlled-background-sharp.png"))
            let rep = NSBitmapImageRep(cgImage: result)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(
                to: output.appendingPathComponent("controlled-background-blurred.png"))
        }
    }
}

@MainActor
final class FrostMenuTests: XCTestCase {
    /// Exact partial fills distinguish unavailable from zero while retaining fourteen neutral tracks.
    func testFourteenBlockFractions() {
        for value: Double? in [nil, 0, 0.07, 0.35, 0.69, 1] {
            let fills = (0..<14).map { SegmentedUsageBar.segmentFill(fraction: value, at: $0) }
            XCTAssertEqual(fills.reduce(0, +), (value ?? 0) * 14, accuracy: 0.000001)
            XCTAssertTrue(fills.allSatisfy { (0...1).contains($0) })
        }
        for i in 0..<9 { XCTAssertEqual(SegmentedUsageBar.segmentFill(fraction: 0.69, at: i), 1) }
        XCTAssertEqual(
            SegmentedUsageBar.segmentFill(fraction: 0.69, at: 9), 0.66, accuracy: 0.000001)
        XCTAssertEqual(SegmentedUsageBar.segmentFill(fraction: 0.69, at: 10), 0)
        XCTAssertEqual(UsageWindow.unknown.remainingPercentText, "--%")
        XCTAssertEqual(UsageWindow(usedFraction: 1, resetsAt: nil).remainingPercentText, "0%")
    }

    /// Render the production meter at card and list widths; no independent drawing substitutes its blocks.
    func testQuotaStatesAtNarrowAndWideWidths() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.finishLaunching()
        let values: [Double?] = [nil, 0, 0.07, 0.35, 0.69, 1]
        let loc = LocalizationManager.shared
        let originalLanguage = loc.language
        defer { loc.language = originalLanguage }
        loc.language =
            ProcessInfo.processInfo.environment["AISWITCHER_LANG"] == "zh-Hans"
            ? .chinese : .english
        let locale = loc.locale
        for dark in [false, true] {
            for width: CGFloat in [236, 364] {
                let view = VStack(spacing: 12) {
                    ForEach(values.indices, id: \.self) { i in
                        MenuQuotaRow(
                            label: appLocalized(i % 2 == 0 ? "card.window.5h" : "card.window.7d"),
                            window: UsageWindow(
                                usedFraction: values[i].map { 1 - $0 },
                                resetsAt: values[i] == nil
                                    ? nil
                                    : ISO8601DateFormatter().date(from: "2026-12-19T12:00:00Z")),
                            locale: locale)
                    }
                }.padding(12).frame(width: width + 24)
                    .background(MenuPalette.surface(dark ? .dark : .light))
                    .environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: view)
                host.setFrameSize(host.fittingSize)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(350))
                host.setFrameSize(host.fittingSize)
                XCTAssertEqual(host.bounds.width, width + 24, accuracy: 1)
                if let path = ProcessInfo.processInfo.environment["AISWITCHER_UI_EVIDENCE"] {
                    try FileManager.default.createDirectory(
                        atPath: path, withIntermediateDirectories: true)
                    let bitmap = try XCTUnwrap(
                        NSBitmapImageRep(
                            bitmapDataPlanes: nil,
                            pixelsWide: Int(ceil(host.bounds.width)),
                            pixelsHigh: Int(ceil(host.bounds.height)),
                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                    bitmap.size = host.bounds.size
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                        .write(
                            to: URL(fileURLWithPath: path).appendingPathComponent(
                                "quota-\(dark ? "dark" : "light")-\(Int(width)).png"))
                }
            }
        }
    }

    /// Transient layout/scope navigation preserves UUID identity and never writes or requests usage.
    func testLayoutAndCLIScopeArePresentationOnly() async throws {
        XCTAssertEqual(MenuAccountLayout.grid.contentWidth(availableWidth: 1000), 584)
        XCTAssertEqual(MenuAccountLayout.single.contentWidth(availableWidth: 1000), 420)
        XCTAssertEqual(MenuAccountLayout.grid.contentWidth(availableWidth: 292), 292)
        XCTAssertFalse(MenuAccountLayout.grid.usesGrid(availableWidth: 559))
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let manager = try await multiAccountFixture(at: base, count: 4, cli: false)
        let before = try Data(contentsOf: base.appendingPathComponent("accounts.json"))
        let ids = manager.accounts.map(\.id)
        let active = manager.activeAccountIDs
        let browser = MenuAccountBrowserState()
        browser.provider = .codex
        browser.query = "retained query"
        browser.toggleDetails(ids[0])
        browser.changeLayout()
        XCTAssertEqual(browser.layout, .single)
        XCTAssertEqual(browser.provider, .codex)
        XCTAssertEqual(browser.query, "retained query")
        XCTAssertEqual(browser.expandedAccountID, ids[0])
        XCTAssertFalse(browser.showsCLI)
        browser.locateCLI()
        browser.projectionChanged(accounts: manager.accounts)
        XCTAssertEqual(browser.provider, .gemini)
        XCTAssertEqual(browser.query, "")
        XCTAssertTrue(browser.showsCLI)
        XCTAssertEqual(browser.scrollRequest?.target, .currentCLI)
        XCTAssertEqual(manager.accounts.map(\.id), ids)
        XCTAssertEqual(manager.activeAccountIDs, active)
        XCTAssertEqual(try Data(contentsOf: base.appendingPathComponent("accounts.json")), before)
    }

    /// Native fallback and real blur configuration are tested separately from unsupported desktop sampling.
    func testMaterialHasFullStrengthBlurAndSafeFallback() {
        let view = MenuMaterialView(frame: CGRect(x: 0, y: 0, width: 584, height: 592))
        view.configure(dark: false, opaque: false, increasedContrast: false)
        view.layoutSubtreeIfNeeded()
        XCTAssertTrue(view.usesOpaqueFallback)
        XCTAssertEqual(view.effect.material, .menu)
        XCTAssertEqual(view.effect.blendingMode, .behindWindow)
        XCTAssertEqual(view.effect.alphaValue, 1)
        XCTAssertEqual(view.alphaValue, 1)
        XCTAssertEqual(view.effect.frame, view.bounds)
        for dark in [false, true] {
            view.configure(dark: dark, opaque: true, increasedContrast: false)
            XCTAssertTrue(view.usesOpaqueFallback)
            view.configure(dark: dark, opaque: false, increasedContrast: true)
            XCTAssertTrue(view.usesOpaqueFallback)
        }
    }

    /// Production components and callbacks produce all primary language/appearance/layout comparisons.
    func testCountsScopesAndLayoutTransitionsConverge() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.finishLaunching()
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let cases: [(Int, Provider?, CGFloat, CGFloat, NSScroller.Style)] = [
            (0, nil, 600, 1432, .overlay), (2, nil, 600, 1432, .legacy),
            (4, nil, 600, 292, .legacy), (12, nil, 600, 1432, .overlay),
            (30, nil, 1014, 1432, .legacy), (30, .codex, 600, 1432, .overlay),
            (30, .gemini, 600, 1432, .legacy),
        ]
        for (index, item) in cases.enumerated() {
            let (count, provider, height, width, style) = item
            let manager = try await multiAccountFixture(
                at: base.appendingPathComponent("case-\(index)"),
                count: count, only: provider, cli: true, longNames: index == 2)
            let h = FrostMenuHost(
                manager: manager, dark: index % 2 == 1,
                style: style, height: height, width: width)
            defer { h.close() }
            try await h.settle()
            XCTAssertLessThanOrEqual(h.host.bounds.height, min(640, height - 8) + 0.5)
            let scroll = try XCTUnwrap(h.descendants(MenuPanelScrollView.self).first)
            XCTAssertFalse(scroll.drawsBackground)
            XCTAssertFalse(scroll.contentView.drawsBackground)
            try h.capture("matrix-\(index)-top")
            let callbacks = h.trace.sizes.count
            if count >= 12 {
                h.browser.provider = provider ?? .claude
                try await h.settle()
                try h.capture("matrix-\(index)-scope")
            }
            if let account = manager.accounts.first {
                h.browser.locateAccount(account.id, manager: manager)
                h.browser.toggleDetails(account.id)
                try await h.settle()
                XCTAssertEqual(h.browser.expandedAccountID, account.id)
                h.browser.changeLayout()
                try await h.settle()
                XCTAssertEqual(h.browser.expandedAccountID, account.id)
                h.browser.toggleDetails(account.id)
            }
            h.browser.query = "no synthetic account matches"
            h.browser.provider = .codex
            try await h.settle()
            XCTAssertFalse(h.browser.showsCLI)
            XCTAssertNil(h.browser.expandedAccountID)
            XCTAssertLessThan(h.host.bounds.height, 400)
            try h.capture("matrix-\(index)-empty")
            h.browser.locateCLI()
            try await h.settle()
            XCTAssertTrue(h.browser.showsCLI)
            // Locate aligns the CLI start; a taller-than-viewport CLI need not align its bottom.
            XCTAssertEqual(h.browser.scrollRequest?.target, .currentCLI)
            if scroll.documentView!.bounds.height > scroll.contentSize.height {
                XCTAssertGreaterThan(scroll.documentVisibleRect.minY, 0)
            }
            try h.capture("matrix-\(index)-cli")
            let bottom = max(0, scroll.documentView!.bounds.height - scroll.contentSize.height)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: bottom))
            scroll.reflectScrolledClipView(scroll.contentView)
            XCTAssertEqual(
                scroll.documentVisibleRect.maxY, scroll.documentView!.bounds.maxY, accuracy: 2)
            NotificationCenter.default.post(
                name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
            try await h.settle()
            XCTAssertGreaterThan(h.trace.sizes.count, callbacks)
        }
    }

    /// Production components and callbacks produce all primary language/appearance/layout comparisons.
    func testNativeFirstPreviews() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.finishLaunching()
        XCTAssertNil(NSApplication.shared.delegate)
        let loc = LocalizationManager.shared
        let old = loc.language
        defer { loc.language = old }
        loc.language =
            ProcessInfo.processInfo.environment["AISWITCHER_LANG"] == "zh-Hans"
            ? .chinese : .english
        let style: NSScroller.Style =
            ProcessInfo.processInfo.environment["AISWITCHER_TEST_SCROLLER"] == "legacy"
            ? .legacy : .overlay
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let manager = try await visualReferenceManager(at: base, meterReference: true)
        let prefix = "\(loc.language.rawValue)-\(style.rawValue)"
        for dark in [false, true] {
            let h = FrostMenuHost(manager: manager, dark: dark, style: style)
            defer { h.close() }
            try await h.settle()
            try h.capture(prefix + (dark ? "-dark" : "-light") + "-grid")
            let reference = FrostMenuHost(manager: manager, dark: dark, style: style)
            try await reference.settle()
            try reference.installBlurredReference(dark: dark)
            try reference.capture(
                prefix + (dark ? "-dark" : "-light") + "-blur-reference",
                material:
                    "controlled Gaussian-blurred synthetic background; NOT WindowServer material capture"
            )
            reference.close()
            if !dark {
                h.browser.changeLayout()
                try await h.settle()
                try h.capture(prefix + "-light-single")
                h.browser.changeLayout()
                h.browser.provider = .codex
                try await h.settle()
                try h.capture(prefix + "-light-codex")
                h.browser.locateCLI()
                try await h.settle()
                try h.capture(prefix + "-light-cli")
                h.browser.provider = nil
                h.browser.toggleDetails(manager.accounts[0].id)
                try await h.settle()
                try h.capture(prefix + "-light-detail")
            }
        }
    }
}
