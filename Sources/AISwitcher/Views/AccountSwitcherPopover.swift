import SwiftUI

/// Hover-opened account switcher attached to the Account Settings menu row.
/// It mirrors a native macOS submenu: active accounts have checkmarks, rows
/// switch immediately, and the final action opens full account management.
struct AccountSwitcherPopover: View {
    @Bindable var accounts: AccountsManager
    let loc: LocalizationManager
    let solidBackground: Bool
    let onSelect: (Account) -> Void
    let onOpenSettings: () -> Void

    @State private var hoveredAccountID: UUID?
    @State private var settingsHovering = false

    @State private var documentHeight: CGFloat = 1
    @State private var gutter: CGFloat = 0
    @Environment(\.menuPanelMaximumSize) private var maximumSize
    @Environment(\.menuPanelScrollerStyle) private var style

    /// Saved-account switcher with one bounded list and a fixed management action.
    /// Its explicit switching semantics are retained; rendering never activates an account.
    var body: some View {
        let width = min(252, maximumSize.width)
        VStack(alignment: .leading, spacing: 0) {
            Text(loc.string("menu.account_switcher"))
                .font(.system(size: 11.5)).foregroundStyle(.secondary).padding(10)
            MenuDocumentViewport(
                content: AnyView(accountRows), contentWidth: width,
                style: style, request: nil
            ) { size in
                documentHeight = size.height
                gutter = max(0, size.width - width)
            }
            .frame(height: min(documentHeight, max(1, min(480, maximumSize.height - 90))))
            managementAction
        }
        .frame(width: min(width + gutter, maximumSize.width))
        .menuGlassPanel(solidBackground: solidBackground, cornerRadius: 12, castsShadow: true)
        .presentationBackground(.clear)
        .environment(\.locale, loc.locale)
    }

    /// Rows grouped under provider headings: each provider has its own active account,
    /// so an ungrouped list with several checkmarks read like a multi-select.
    private var accountRows: some View {
        let providers = accounts.visibleProviders
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(providers) { provider in
                if providers.count > 1 {
                    Text(provider.displayName)
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 11).padding(.top, provider == providers.first ? 2 : 8)
                        .padding(.bottom, 2)
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(accounts.accounts(for: provider)) { account in
                    accountRow(account)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func accountRow(_ account: Account) -> some View {
        Button {
            onSelect(account)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .regular))
                    .opacity(accounts.isActive(account) ? 1 : 0)
                    .frame(width: 15)

                MenuProviderMark(provider: account.provider)

                Text(Self.title(for: account))
                    .font(.system(size: 14.5, weight: .regular))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .background(rowBackground(isHovered: hoveredAccountID == account.id))
        }
        .buttonStyle(.plain)
        .disabled(AntigravityUsageStore.isAntigravityAccountID(account.accountID))
        .help(
            AntigravityUsageStore.isAntigravityAccountID(account.accountID)
                ? loc.string("menu.agy_read_only") : Self.title(for: account)
        )
        .accessibilityIdentifier("switcher.account.\(account.id)")
        .onHover { isHovering in
            hoveredAccountID = isHovering ? account.id : nil
        }
        .accessibilityValue(
            accounts.isActive(account) ? loc.string("card.active") : ""
        )
    }

    private var managementAction: some View {
        VStack(spacing: 0) {

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(height: 1)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)

            Button(action: onOpenSettings) {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12.5, weight: .regular))
                        .frame(width: 15)
                    Text(loc.string("settings.manage_accounts"))
                        .font(.system(size: 14, weight: .regular))
                    Spacer(minLength: 4)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
                .background(rowBackground(isHovered: settingsHovering))
            }
            .buttonStyle(.plain)
            .onHover { settingsHovering = $0 }
        }
    }

    /// Format one submenu row consistently with the account cards.
    ///
    /// - Parameter account: Managed Codex or Claude account.
    /// - Returns: Display label followed by the provider plan in parentheses.
    nonisolated static func title(for account: Account) -> String {
        "\(account.displayLabel) (\(account.plan.displayName))"
    }

    private func rowBackground(isHovered: Bool) -> some View {
        MenuRowBackground(isHighlighted: isHovered)
    }
}
