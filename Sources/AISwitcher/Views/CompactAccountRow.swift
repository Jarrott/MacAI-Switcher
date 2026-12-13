import SwiftUI

/// Production account presentation shared by list and grid. Browse/usage never calls onSwitch.
/// Identity, active state, pending/errors and detail callbacks are supplied from the current model.
struct CompactAccountRow<Details: View>: View {
    let account: Account
    let isActive: Bool
    let isExpanded: Bool
    let isRefreshing: Bool
    let isSwitching: Bool
    let refreshError: String?
    let switchError: String?
    let locale: Locale
    let canReorder: Bool
    let dragCoordinateSpace: String
    let onDragChanged: (DragGesture.Value) -> Void
    let onDragEnded: () -> Void
    let onBrowse: () -> Void
    let onSwitch: () -> Void
    var grid = false
    @ViewBuilder let details: Details
    @FocusState private var switchFocused: Bool
    @State private var hovering = false

    private var canSwitch: Bool { !AntigravityUsageStore.isAntigravityAccountID(account.accountID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if grid {
                HStack(spacing: 6) {
                    MenuProviderMark(provider: account.provider)
                    Text(account.provider.displayName).font(.system(size: 12, weight: .medium))
                    Text(account.plan.displayName).font(.system(size: 11.5)).foregroundStyle(
                        .secondary)
                    Spacer(minLength: 2)
                    switchControl
                }.frame(height: 26)
            }
            HStack(spacing: 7) {
                if !grid { MenuProviderMark(provider: account.provider) }
                Button(action: onBrowse) {
                    HStack(spacing: 5) {
                        Text(account.displayLabel).font(.system(size: 14.5, weight: .medium))
                            .lineLimit(isExpanded ? nil : 1).truncationMode(.middle)
                            .fixedSize(horizontal: false, vertical: isExpanded)
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9.5)).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("account.browse.\(account.id)")
                .accessibilityLabel(account.displayLabel)
                .accessibilityValue(appLocalized(isExpanded ? "menu.expanded" : "menu.collapsed"))
                .help(account.displayLabel)
                if !grid {
                    Text(account.plan.displayName).font(.system(size: 11.5)).foregroundStyle(
                        .secondary
                    ).fixedSize()
                }
                Spacer(minLength: 2)
                if !grid { switchControl }
                if canReorder { reorderGrip }
            }
            if !isExpanded {
                if account.provider == .gemini {
                    GoogleUsageView(
                        account: account, awaitingUpdate: refreshError != nil || isRefreshing,
                        locale: locale, errorMessage: refreshError, showsDetails: false)
                    if !canSwitch {
                        Text(appLocalized("menu.agy_read_only")).font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    VStack(spacing: 7) {
                        MenuQuotaRow(
                            label: appLocalized("card.window.5h"), window: account.usage.fiveHour,
                            locale: locale)
                        MenuQuotaRow(
                            label: appLocalized("card.window.7d"), window: account.usage.sevenDay,
                            locale: locale)
                    }
                    if isRefreshing || refreshError != nil || account.usage.fetchedAt == nil {
                        HStack(spacing: 5) {
                            if isRefreshing { ProgressView().controlSize(.mini) }
                            Text(
                                Self.summaryText(
                                    usage: account.usage,
                                    awaitingUpdate: refreshError != nil || isRefreshing,
                                    locale: locale))
                        }.font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
            }
            if let refreshError, !isExpanded {
                Label(
                    appLocalized("menu.usage_warning") + " · " + refreshError,
                    systemImage: "exclamationmark.circle"
                )
                .font(.system(size: 11.5)).foregroundStyle(.orange).lineLimit(2)
                .help(refreshError).accessibilityLabel(refreshError)
            }
            if let switchError {
                Label(switchError, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11.5)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isExpanded {
                details
            }
        }
        .foregroundStyle(.primary).padding(12)
        .frame(
            maxWidth: .infinity, maxHeight: grid && !isExpanded ? .infinity : nil,
            alignment: .topLeading
        )
        .modifier(MenuCardSurface())
        .overlay(
            RoundedRectangle(cornerRadius: 12).strokeBorder(
                Color.primary.opacity(hovering ? 0.12 : 0), lineWidth: 0.5)
        )
        .onHover { hovering = $0 }
    }

    @ViewBuilder private var switchControl: some View {
        if isActive {
            Label(appLocalized("card.active"), systemImage: "checkmark.circle.fill")
                .font(.system(size: 11.5)).foregroundStyle(Color.accentColor)
                .fixedSize().help(appLocalized("card.active"))
        } else if canSwitch {
            Button(action: onSwitch) {
                Group {
                    if isSwitching {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(appLocalized("menu.switch"))
                    }
                }.frame(minWidth: 38, minHeight: 26).contentShape(Rectangle())
            }
            .font(.system(size: 12, weight: .medium)).buttonStyle(.borderless)
            .focused($switchFocused).disabled(isSwitching)
            .help(String(format: appLocalized("menu.switch_named"), account.displayLabel))
            .accessibilityIdentifier("account.switch.\(account.id)")
            .accessibilityLabel(
                String(format: appLocalized("menu.switch_named"), account.displayLabel))
        }
    }

    private var reorderGrip: some View {
        Image(systemName: "line.3.horizontal").font(.system(size: 10.5))
            .foregroundStyle(.secondary).frame(width: 20, height: 24).contentShape(Rectangle())
            .help(appLocalized("reorder.account_help")).accessibilityHidden(true)
            .gesture(
                DragGesture(minimumDistance: 5, coordinateSpace: .named(dragCoordinateSpace))
                    .onChanged(onDragChanged).onEnded { _ in onDragEnded() })
    }

    /// Existing persisted sample-time wording; waiting/error states never acquire a new timestamp.
    static func summaryText(usage: Usage, awaitingUpdate: Bool, locale: Locale) -> String {
        guard let date = usage.fetchedAt, !awaitingUpdate else {
            return AccountCardView.usageStatusText(
                usage: usage, awaitingUpdate: awaitingUpdate, locale: locale)
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeStyle = .short
        return String(format: appLocalized("menu.sample_short"), formatter.string(from: date))
    }
}
