import AppKit
import SwiftUI
import XCTest

@testable import AISwitcher

/// Offscreen production hosting/scroll measurements; never orders a window or changes foreground focus.
@MainActor
final class MenuPanelLayoutTests: XCTestCase {
    func testShortHostedDocumentKeepsNaturalSize() {
        let viewport = MenuPanelScrollView(
            content: AnyView(Text("Short menu").frame(width: 320, height: 120)),
            onSizeChange: { _ in })
        let frame = MenuPanelLayout.frame(
            content: viewport.measuredSize,
            anchor: CGRect(x: 200, y: 1000, width: 24, height: 24),
            visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 1014))
        viewport.setFrameSize(frame.size)
        viewport.layoutSubtreeIfNeeded()
        XCTAssertEqual(viewport.bounds.height, 120, accuracy: 1)
        XCTAssertEqual(viewport.documentView?.bounds.height, 120)
        XCTAssertEqual(viewport.documentVisibleRect.height, 120, accuracy: 1)
    }

    func testPlacementContainsBothAnchorsAndPreservesShortNaturalSize() {
        for height: CGFloat in [300, 600, 1014, 1050] {
            let visible = CGRect(x: -1440, y: -200, width: 1440, height: height)
            for anchorY in [visible.minY, visible.maxY, visible.midY] {
                for natural: CGFloat in [120, 1198, 2600] {
                    let frame = MenuPanelLayout.frame(
                        content: CGSize(width: 320, height: natural),
                        anchor: CGRect(x: -20, y: anchorY, width: 24, height: 24),
                        visibleFrame: visible)
                    XCTAssertTrue(visible.contains(frame))
                    XCTAssertEqual(frame.height, min(natural, height - 8))
                    XCTAssertEqual(frame.width, 320)
                }
            }
        }
    }

    /// The r5 full-document contract is replaced by fixed chrome plus one bounded document.
    func testProductionFourAccountDocumentScrollsWithinScreenAndReachesActions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manager = try await multiAccountFixture(at: directory, count: 4)
        for height: CGFloat in [600, 1014, 1050] {
            let fixture = MenuNativeTestHost(manager: manager, height: height)
            defer { fixture.close() }
            try await fixture.settle()
            let viewport = try XCTUnwrap(fixture.scrollViews().first)
            let document = try XCTUnwrap(viewport.documentView)
            XCTAssertEqual(document.bounds.width, 584, accuracy: 1)
            XCTAssertLessThanOrEqual(fixture.host.bounds.height, min(640, height - 8))
            XCTAssertTrue(fixture.screen.contains(fixture.panel.frame))
            let offset = max(0, document.bounds.height - viewport.contentSize.height)
            viewport.contentView.scroll(to: CGPoint(x: 0, y: document.isFlipped ? offset : 0))
            viewport.reflectScrolledClipView(viewport.contentView)
            XCTAssertEqual(
                viewport.documentVisibleRect.maxY,
                document.isFlipped ? document.bounds.maxY : viewport.contentSize.height, accuracy: 1
            )
        }
    }
}
