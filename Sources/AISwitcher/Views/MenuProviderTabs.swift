import SwiftUI

/// Four equal native buttons with selected semantics and local keyboard focus; never an activation action.
struct MenuProviderTabs: View {
    @Binding var provider: Provider?
    let loc: LocalizationManager
    @Environment(\.menuPanelContentWidth) private var width
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedIndex: Int?
    @Namespace private var selection
    private let choices: [Provider?] = [nil, .codex, .claude, .gemini]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(choices.indices, id: \.self) { index in
                Button {
                    provider = choices[index]
                } label: {
                    HStack(spacing: 6) {
                        if width >= 380 {
                            if let item = choices[index] {
                                MenuProviderMark(provider: item, size: 14)
                            } else {
                                Image(systemName: "square.grid.2x2").font(.system(size: 13))
                            }
                        }
                        Text(choices[index]?.displayName ?? loc.string("menu.all"))
                            .font(
                                .system(
                                    size: 13,
                                    weight: provider == choices[index] ? .semibold : .medium)
                            )
                            .lineLimit(1).fixedSize()
                    }.frame(maxWidth: .infinity, minHeight: 31).contentShape(Rectangle())
                }
                .buttonStyle(MenuTabButtonStyle(selected: provider == choices[index]))
                .background {
                    if provider == choices[index] {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(
                                scheme == .dark
                                    ? Color.white.opacity(0.17) : Color.white.opacity(0.94)
                            )
                            .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
                            .matchedGeometryEffect(id: "selected", in: selection)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 9).strokeBorder(
                        focusedIndex == index ? Color.accentColor : .clear, lineWidth: 2)
                )
                .focused($focusedIndex, equals: index)
                .accessibilityAddTraits(provider == choices[index] ? .isSelected : [])
                .accessibilityValue(provider == choices[index] ? loc.string("menu.selected") : "")
                .accessibilityIdentifier("menu.provider.\(choices[index]?.rawValue ?? "all")")
                .help(choices[index]?.displayName ?? loc.string("menu.all"))
            }
        }
        .padding(3)
        .background(
            Color.primary.opacity(contrast == .increased ? 0.14 : 0.065),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: provider)
        .onMoveCommand { direction in
            guard let index = focusedIndex else { return }
            let offset = direction == .left ? -1 : direction == .right ? 1 : 0
            guard offset != 0 else { return }
            let next = min(choices.count - 1, max(0, index + offset))
            focusedIndex = next
            provider = choices[next]
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(loc.string("menu.scope"))
        .accessibilityIdentifier("menu.providerFilter")
    }
}

private struct MenuTabButtonStyle: ButtonStyle {
    let selected: Bool
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(selected ? Color.primary : Color.secondary)
            .background(
                Color.primary.opacity(configuration.isPressed ? 0.13 : hovering ? 0.06 : 0),
                in: RoundedRectangle(cornerRadius: 9)
            )
            .onHover { hovering = $0 }
    }
}
