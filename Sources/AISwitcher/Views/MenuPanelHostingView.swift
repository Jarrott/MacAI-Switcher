import AppKit
import SwiftUI

private struct MenuMaximumSizeKey: EnvironmentKey {
    static let defaultValue = CGSize(width: 1600, height: 640)
}
private struct MenuScrollerStyleKey: EnvironmentKey {
    static let defaultValue: NSScroller.Style = .overlay
}
extension EnvironmentValues {
    /// Available panel extent, excluding screen margins. Views cap their height at 640 points.
    var menuPanelMaximumSize: CGSize {
        get { self[MenuMaximumSizeKey.self] }
        set { self[MenuMaximumSizeKey.self] = newValue }
    }
    var menuPanelScrollerStyle: NSScroller.Style {
        get { self[MenuScrollerStyleKey.self] }
        set { self[MenuScrollerStyleKey.self] = newValue }
    }
}

@MainActor @Observable private final class MenuPresentationSize {
    var maximum: CGSize
    init(_ maximum: CGSize) { self.maximum = maximum }
}

/// Non-scrolling native host for fixed chrome and the one inner account-list viewport.
/// Measuring this host never orders a window, activates an app or reads credentials.
final class MenuPanelHostingView: NSHostingView<AnyView> {
    private let sizing: MenuPresentationSize
    private(set) var measuredSize = CGSize.zero

    /// Host a menu with fixed chrome and report its naturally measured, screen-constrained size.
    /// - Parameters:
    ///   - content: Menu content, including its independent bounded account viewport.
    ///   - maximumSize: Available screen extent after margins; passed through the environment.
    ///   - scrollerStyle: Local native scrollbar style, without writing system preferences.
    ///   - onSizeChange: Main-actor callback for each distinct positive geometry measurement;
    ///     it may run during initial layout or later updates and can resize the owning panel.
    /// - Side effects: Installs the root, performs initial layout and updates this host's frame.
    ///   Invalid/unchanged measurements are ignored; no window is ordered or activated.
    init(
        content: AnyView, maximumSize: CGSize, scrollerStyle: NSScroller.Style = .overlay,
        onSizeChange: @escaping (CGSize) -> Void
    ) {
        sizing = MenuPresentationSize(maximumSize)
        super.init(rootView: AnyView(EmptyView()))
        sizingOptions = []
        autoresizingMask = []
        rootView = AnyView(
            MenuPresentationRoot(content: content, sizing: sizing, style: scrollerStyle) {
                [weak self] size in
                guard let self, size.width > 0, size.height > 0, size != self.measuredSize else {
                    return
                }
                self.measuredSize = size
                self.setFrameSize(size)
                onSizeChange(size)
            })
        layoutSubtreeIfNeeded()
    }

    @available(*, unavailable)
    required init(rootView: AnyView) { fatalError("Use init(content:maximumSize:onSizeChange:)") }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    /// Update screen constraints without rebuilding menu UI state or issuing provider commands.
    func constrain(to size: CGSize) { sizing.maximum = size }
}

private struct MenuPresentationRoot: View {
    let content: AnyView
    let sizing: MenuPresentationSize
    let style: NSScroller.Style
    let measured: (CGSize) -> Void
    var body: some View {
        content
            .environment(\.menuPanelMaximumSize, sizing.maximum)
            .environment(
                \.menuPanelContentWidth,
                min(MenuBarPanelController.panelWidth, sizing.maximum.width)
            )
            .environment(\.menuPanelScrollerStyle, style)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                measured($0)
            }
    }
}

/// The single bounded native scroll area shared by the menu and separate switcher popover.
/// Scroll requests are UI-only and use top-origin document geometry, never account commands.
struct MenuDocumentViewport: NSViewRepresentable {
    let content: AnyView
    var contentWidth: CGFloat = 400
    let style: NSScroller.Style
    var request: MenuAccountBrowserState.ScrollRequest?
    var targets: [MenuAccountBrowserState.Target: CGRect] = [:]
    let onSizeChange: (CGSize) -> Void

    @MainActor final class Coordinator {
        var lastRequest: UUID?
        var pending: Task<Void, Never>?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> MenuPanelScrollView {
        let view = MenuPanelScrollView(
            content: content, scrollerStyle: style, contentWidth: contentWidth,
            transparentBackground: true, onSizeChange: onSizeChange)
        view.layer?.cornerRadius = 0
        return view
    }
    /// Update the native document and coalesce one UUID-tagged navigation request after layout.
    /// - Parameters:
    ///   - view: Existing viewport whose document/width are updated without replacing its clip.
    ///   - context: SwiftUI coordinator holding the last consumed request UUID and pending task.
    /// - Side effects: Cancels the preceding task, then schedules an unconsumed request only when
    ///   its target geometry exists. After the layout delay, it clamps the top-origin target to
    ///   the current document/clip extent, scrolls and records the request UUID. Cancellation or
    ///   a missing view/document leaves the request unconsumed. No provider command is issued.
    func updateNSView(_ view: MenuPanelScrollView, context: Context) {
        view.updateContent(content, contentWidth: contentWidth)
        context.coordinator.pending?.cancel()
        guard let request, context.coordinator.lastRequest != request.id,
            request.target == .top || targets[request.target] != nil
        else { return }
        let coordinator = context.coordinator
        // Coalesce projection geometry before consuming the UUID request. A filter can move a
        // surviving row; applying its previous frame synchronously would locate the wrong row.
        let target = request.target == .top ? 0 : max(0, (targets[request.target]?.minY ?? 0) - 6)
        coordinator.pending = Task { @MainActor [weak view] in
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled, let view, let document = view.documentView else { return }
            view.layoutSubtreeIfNeeded()
            let limit = max(0, document.bounds.height - view.contentSize.height)
            let offset = min(target, limit)
            view.contentView.scroll(
                to: CGPoint(x: 0, y: document.isFlipped ? offset : limit - offset))
            view.reflectScrolledClipView(view.contentView)
            coordinator.lastRequest = request.id
        }
    }
}
