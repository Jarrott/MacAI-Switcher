import SwiftUI

/// Branded menu section that groups every managed account for one provider.
/// When multiple provider sections exist, only the explicit trailing grip reorders them.
struct ProviderSectionView<Content: View>: View {
    let provider: Provider
    var accountCount: Int? = nil
    var canReorder: Bool = false
    var isDragging: Bool = false
    var dragCoordinateSpace: String = "menu-accounts-space"
    var onDragChanged: ((DragGesture.Value) -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil
    @ViewBuilder let content: Content

    @State private var headerHovering = false

    /// Create a provider section around account cards supplied by the menu.
    init(
        provider: Provider,
        accountCount: Int? = nil,
        canReorder: Bool = false,
        isDragging: Bool = false,
        dragCoordinateSpace: String = "menu-accounts-space",
        onDragChanged: ((DragGesture.Value) -> Void)? = nil,
        onDragEnded: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.provider = provider
        self.accountCount = accountCount
        self.canReorder = canReorder
        self.isDragging = isDragging
        self.dragCoordinateSpace = dragCoordinateSpace
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Text(provider.displayName).font(.system(size: 12.5, weight: .medium))
                if let accountCount, accountCount > 1 {
                    Text("\(accountCount)").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if canReorder, let onDragChanged, let onDragEnded {
                    Image(systemName: "line.3.horizontal").font(.system(size: 11))
                        .foregroundStyle(.secondary).frame(width: 22, height: 24).contentShape(
                            Rectangle()
                        )
                        .help(appLocalized("reorder.section_help")).accessibilityHidden(true)
                        .gesture(
                            DragGesture(
                                minimumDistance: 5, coordinateSpace: .named(dragCoordinateSpace)
                            )
                            .onChanged(onDragChanged).onEnded { _ in onDragEnded() })
                }
            }.padding(.horizontal, 3)
            content
        }
        .foregroundStyle(.primary)
    }
}
