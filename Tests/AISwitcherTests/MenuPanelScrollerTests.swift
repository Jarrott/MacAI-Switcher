import AppKit
import SwiftUI
import XCTest

@testable import AISwitcher

/// Native first-instance tests. Run each initial style in a fresh process; no defaults or windows activate.
@MainActor
final class MenuPanelScrollerTests: XCTestCase {
    @MainActor private final class Owner {
        var panel: NSPanel?
        var screen = CGRect(x: -1440, y: -200, width: 1440, height: 600)
        var bottomAnchor = false
        var callbacks = 0
        func resize(_ size: CGSize) {
            callbacks += 1
            panel?.setFrame(
                MenuPanelLayout.frame(
                    content: size,
                    anchor: CGRect(
                        x: screen.maxX - 24, y: bottomAnchor ? screen.minY : screen.maxY,
                        width: 24, height: 24), visibleFrame: screen), display: false)
        }
    }

    private func initializeAppKit() async throws {
        let app = NSApplication.shared
        XCTAssertNil(app.delegate)
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        try await Task.sleep(for: .milliseconds(100))
    }

    private func panel(_ viewport: MenuPanelScrollView, owner: Owner) -> NSPanel {
        let panel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        owner.panel = panel
        panel.contentView = viewport
        owner.resize(viewport.measuredSize)
        return panel
    }

    private func settle(_ viewport: MenuPanelScrollView, owner: Owner) async throws {
        owner.resize(viewport.measuredSize)
        viewport.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        viewport.layoutSubtreeIfNeeded()
        XCTAssertFalse(try XCTUnwrap(owner.panel).isVisible)
        XCTAssertTrue(owner.screen.contains(try XCTUnwrap(owner.panel).frame))
        XCTAssertLessThanOrEqual(
            viewport.documentView!.bounds.width, viewport.contentSize.width + 1)
        XCTAssertEqual(viewport.documentVisibleRect.minX, 0, accuracy: 1)
        XCTAssertLessThanOrEqual(viewport.bounds.height, owner.screen.height - 8)
    }

    /// Fixed chrome replaces the old outer scroll; native gutter and first-notification guards remain.
    func testFirstNativeProductionMenuAndStyleChanges() async throws {
        try await initializeAppKit()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let initial: NSScroller.Style =
            ProcessInfo.processInfo.environment["AISWITCHER_TEST_SCROLLER"] == "overlay"
            ? .overlay : .legacy
        let manager = try await multiAccountFixture(at: directory, count: 4)
        let fixture = MenuNativeTestHost(manager: manager, style: initial)
        defer { fixture.close() }
        try await fixture.settle()
        let viewport = try XCTUnwrap(fixture.scrollViews().first)
        await manager.refreshAll()
        for style in [initial, initial == .legacy ? .overlay : .legacy, initial] {
            viewport.scrollerStyle = style
            for height: CGFloat in [600, 1014, 1050] {
                fixture.screen.size.height = height
                try await fixture.settle()
                XCTAssertEqual(viewport.scrollerStyle, style)
                XCTAssertEqual(viewport.documentView!.bounds.width, 584, accuracy: 1)
                XCTAssertEqual(viewport.contentSize.width, 584, accuracy: 1)
                let gutter = viewport.bounds.width - viewport.contentSize.width
                XCTAssertEqual(fixture.host.bounds.width, 584 + gutter, accuracy: 1)
                if style == .legacy {
                    XCTAssertGreaterThan(gutter, 0)
                } else {
                    XCTAssertEqual(gutter, 0, accuracy: 1)
                }
                XCTAssertLessThanOrEqual(fixture.host.bounds.height, min(640, height - 8))
            }
            for width: CGFloat in [330, 300, 1440] {
                fixture.screen.size.width = width
                try await fixture.settle()
                XCTAssertLessThanOrEqual(
                    viewport.documentView!.bounds.width, viewport.contentSize.width + 1)
                XCTAssertEqual(viewport.documentVisibleRect.minX, 0, accuracy: 1)
            }
        }
        NotificationCenter.default.post(
            name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        try await fixture.settle()
        XCTAssertEqual(viewport.scrollerStyle, initial)
    }

    @Observable final class HeightState { var height: CGFloat = 120 }
    private struct ResizingDocument: View {
        let state: HeightState
        @Environment(\.menuPanelContentWidth) private var width
        var body: some View { Color.clear.frame(width: width, height: state.height) }
    }

    /// Short→long→short must retile legacy chrome without losing natural height or accumulating width.
    func testShortLongAndShortAgainInBothStyles() async throws {
        try await initializeAppKit()
        for style in [NSScroller.Style.legacy, .overlay] {
            let state = HeightState()
            let owner = Owner()
            let viewport = MenuPanelScrollView(
                content: AnyView(ResizingDocument(state: state)), scrollerStyle: style,
                contentWidth: 320,
                onSizeChange: owner.resize)
            let window = panel(viewport, owner: owner)
            defer {
                window.contentView = nil
                owner.panel = nil
                window.close()
            }
            for height: CGFloat in [120, 1400, 120] {
                state.height = height
                try await settle(viewport, owner: owner)
                XCTAssertEqual(viewport.documentView!.bounds.height, height, accuracy: 1)
                XCTAssertEqual(
                    viewport.bounds.height, min(height, owner.screen.height - 8), accuracy: 1)
                XCTAssertEqual(viewport.contentSize.width, 320, accuracy: 1)
                XCTAssertEqual(viewport.scrollerStyle, style)
            }
        }
    }

    private func capture(_ view: NSView, name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["AISWITCHER_LAYOUT_EVIDENCE"]
        else { return }
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
    }
}
