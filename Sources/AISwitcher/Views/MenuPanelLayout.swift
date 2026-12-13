import AppKit
import SwiftUI

/// Pure placement shared by production and offscreen geometry tests; no screen/window side effects.
enum MenuPanelLayout {
    /// Keep short content natural-sized and constrain tall content to the target screen's usable area.
    /// Both axes are clamped, including bottom anchors and screens with negative coordinates.
    static func frame(content: CGSize, anchor: CGRect, visibleFrame: CGRect) -> CGRect {
        let available = visibleFrame.insetBy(dx: 4, dy: 4)
        let size = CGSize(
            width: min(content.width, max(1, available.width)),
            height: min(content.height, max(1, available.height)))
        return CGRect(
            x: max(available.minX, min(anchor.minX, available.maxX - size.width)),
            y: max(available.minY, min(anchor.minY - size.height, available.maxY - size.height)),
            width: size.width, height: size.height)
    }
}

/// Native scrolling viewport around a naturally sized SwiftUI account document.
/// Fixed navigation/actions live outside this view; the official CLI section stays in the document.
final class MenuPanelScrollView: NSScrollView {
    private let hostingView = NSHostingView(rootView: AnyView(EmptyView()))
    private let sizing = MenuPanelSizing()
    private let onSizeChange: (CGSize) -> Void
    private let initialScrollerStyle: NSScroller.Style
    private var documentSize = CGSize.zero
    private var naturalWidth: CGFloat = 0
    private var isMeasuring = false
    private(set) var measuredSize = CGSize.zero

    /// Host without activating a window or changing system preferences. The chosen local style
    /// defaults to overlay; callbacks report document size plus actual native scroll chrome.
    /// The controller independently caps that request to the current screen's visible frame.
    init(
        content: AnyView, scrollerStyle: NSScroller.Style = .overlay,
        contentWidth: CGFloat = MenuBarPanelController.panelWidth,
        transparentBackground: Bool = false,
        onSizeChange: @escaping (CGSize) -> Void
    ) {
        self.onSizeChange = onSizeChange
        initialScrollerStyle = scrollerStyle
        super.init(frame: .zero)
        sizing.width = contentWidth
        naturalWidth = contentWidth
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollerPreferenceDidChange),
            name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        // Cover the complete viewport, including a native legacy scrollbar gutter. The rounded
        // clipping still belongs to this view; no window activation or system preference changes.
        drawsBackground = !transparentBackground
        backgroundColor = NSColor(Color.menuSolidBackground)
        contentView.drawsBackground = !transparentBackground
        contentView.backgroundColor = backgroundColor
        borderType = .noBorder
        hasVerticalScroller = true
        hasHorizontalScroller = false
        autohidesScrollers = true
        self.scrollerStyle = scrollerStyle
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.masksToBounds = true
        hostingView.sizingOptions = []
        // The menu has a fixed document width; autoresizing it from the initial zero-width
        // viewport would double that width and center half the content outside the viewport.
        hostingView.autoresizingMask = []
        documentView = hostingView
        updateContent(content)
        hostingView.layoutSubtreeIfNeeded()
    }

    /// Replace the same SwiftUI document identity after model/UI projection changes.
    /// Preserves the native clip and local scrollbar preference; performs no account commands.
    func updateContent(_ content: AnyView, contentWidth: CGFloat? = nil) {
        if let contentWidth, naturalWidth != contentWidth {
            naturalWidth = contentWidth
            sizing.width = contentWidth
        }
        hostingView.rootView = AnyView(
            MenuPanelRoot(content: content, sizing: sizing) { [weak self] size in
                guard let self, size.width > 0, size.height > 0, size != self.documentSize else {
                    return
                }
                self.documentSize = size
                if self.naturalWidth == 0 { self.naturalWidth = size.width }
                self.hostingView.setFrameSize(size)
                self.tile()
            })
    }

    required init?(coder: NSCoder) { nil }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// AppKit broadcasts its lazily loaded system preference after the first menu attaches.
    /// Restore this container's chosen style after native observers finish; system defaults stay intact.
    @objc private func scrollerPreferenceDidChange() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.scrollerStyle = self.initialScrollerStyle
            self.tile()
        }
    }

    /// Measure actual AppKit chrome after tiling, never assuming a scrollbar width.
    /// Legacy gutters enlarge the requested panel; a screen-constrained clip reflows the menu
    /// and reports its new height. The controller still clamps both axes to visibleFrame.
    override func tile() {
        super.tile()
        guard !isMeasuring, naturalWidth > 0, documentSize.height > 0 else { return }
        isMeasuring = true
        defer { isMeasuring = false }
        let gutter = max(0, bounds.width - contentSize.width)
        if contentSize.width > 0 {
            sizing.width = min(naturalWidth, contentSize.width)
        }
        let size = CGSize(width: naturalWidth + gutter, height: documentSize.height)
        if size != measuredSize {
            measuredSize = size
            onSizeChange(size)
        }
    }
}

private struct MenuPanelContentWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = MenuBarPanelController.panelWidth
}

extension EnvironmentValues {
    /// Logical menu width after native scroll chrome and screen constraints; no font scaling.
    var menuPanelContentWidth: CGFloat {
        get { self[MenuPanelContentWidthKey.self] }
        set { self[MenuPanelContentWidthKey.self] = newValue }
    }
}

@Observable
@MainActor
private final class MenuPanelSizing {
    var width: CGFloat = MenuBarPanelController.panelWidth
}

/// Measure the complete document rather than the constrained viewport, allowing real overflow scrolling.
private struct MenuPanelRoot: View {
    let content: AnyView
    let sizing: MenuPanelSizing
    let onSizeChange: (CGSize) -> Void

    var body: some View {
        content.environment(\.menuPanelContentWidth, sizing.width)
            .frame(width: sizing.width)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                onSizeChange($0)
            }
    }
}
