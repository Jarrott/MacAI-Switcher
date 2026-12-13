import AppKit
import SwiftUI

/// Presentation-only layout choice. Screen constraints never mutate the user's in-session choice.
enum MenuAccountLayout: String, CaseIterable {
    case single, grid
    /// Resolve the transient choice against available screen width, without storing a preference.
    func usesGrid(availableWidth: CGFloat) -> Bool { self == .grid && availableWidth >= 560 }
    /// Return logical content width; native measured gutter is added by the owning menu.
    func contentWidth(availableWidth: CGFloat) -> CGFloat {
        min(usesGrid(availableWidth: availableWidth) ? 584 : 420, max(1, availableWidth))
    }
}

/// Adaptive menu colors. Filled quota blocks and percentages share the same risk semantics.
enum MenuPalette {
    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.12, green: 0.13, blue: 0.16) : Color(red: 0.96, green: 0.97, blue: 0.98)
    }
    static func card(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased { return scheme == .dark ? Color(white: 0.19) : .white }
        return scheme == .dark ? Color.white.opacity(0.075) : Color.white.opacity(0.66)
    }
    static func quota(_ level: RemainingQuotaLevel, scheme: ColorScheme) -> Color {
        switch level {
        case .unavailable: return .secondary
        case .healthy:
            return scheme == .dark
                ? Color(red: 0.30, green: 0.84, blue: 0.52)
                : Color(red: 0.04, green: 0.46, blue: 0.25)
        case .warning:
            return scheme == .dark
                ? Color(red: 1, green: 0.76, blue: 0.37) : Color(red: 0.58, green: 0.33, blue: 0)
        case .critical:
            return scheme == .dark
                ? Color(red: 1, green: 0.48, blue: 0.52) : Color(red: 0.77, green: 0.15, blue: 0.20)
        }
    }
}

/// Quiet adaptive card; no material per row, so the full-window backdrop stays continuous.
struct MenuCardSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        content.background(
            MenuPalette.card(scheme, contrast: contrast),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    Color.primary.opacity(contrast == .increased ? 0.38 : 0.065),
                    lineWidth: contrast == .increased ? 1 : 0.5))
    }
}

/// The original white OpenAI artwork needs a small neutral backing in light appearance.
struct MenuProviderMark: View {
    let provider: Provider
    var size: CGFloat = 18
    var body: some View {
        ProviderBrandMark(provider: provider, size: size)
            .padding(provider == .codex ? 2 : 0)
            .background(
                provider == .codex ? Color(white: 0.16) : .clear,
                in: RoundedRectangle(cornerRadius: 5)
            )
            .frame(width: size + 4, height: size + 4)
            .accessibilityHidden(true)
    }
}
