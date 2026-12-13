import AppKit
import XCTest

@testable import AISwitcher

/// Fresh-process regression: preserve the complete logical width after loading and first style notification.
@MainActor
final class ViewportClipRegressionTests: XCTestCase {
    func testFirstNativeMenuRetainsFullWidthAfterLoading() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.finishLaunching()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = try await multiAccountFixture(at: directory, count: 4)
        let fixture = MenuNativeTestHost(manager: manager)
        defer { fixture.close() }
        await manager.refreshAll()
        NotificationCenter.default.post(
            name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        for height: CGFloat in [600, 1014, 1050] {
            fixture.screen.size.height = height
            try await fixture.settle()
            let viewport = try XCTUnwrap(fixture.scrollViews().first)
            XCTAssertEqual(viewport.documentView!.bounds.width, 584, accuracy: 1)
            XCTAssertEqual(viewport.contentSize.width, 584, accuracy: 1)
            XCTAssertEqual(fixture.host.bounds.height, min(640, height - 8), accuracy: 1)
            XCTAssertEqual(viewport.documentVisibleRect.minX, 0, accuracy: 1)
        }
    }
}
