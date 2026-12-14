import SwiftUI

/// One account block in the dropdown: active checkmark, name + plan,
/// two provider usage rows, and (for Codex/Claude) the resets-available line.
struct AccountCardView: View {
    let account: Account
    let isActive: Bool
    let isRefreshing: Bool
    let isResetting: Bool
    let errorMessage: String?
    let locale: Locale
    /// The compact menu owns browsing and switching; its details have no title action or nested Google disclosure.
    var showsTitle = true
    var canReorder: Bool = false
    var isDragging: Bool = false
    var dragCoordinateSpace: String = "menu-accounts-space"
    var onDragChanged: ((DragGesture.Value) -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil
    let onSelect: () -> Void
    let onConsumeReset: (_ creditID: String?) async throws -> UsageService.ResetOutcome

    @State private var titleHovering = false
    @State private var cardHovering = false
    @State private var gripHovering = false
    @State private var resetsHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsTitle {
                // Legacy full-card callers retain their explicit title action.
                HStack(spacing: 4) {
                    Button(action: onSelect) {
                        HStack(spacing: 7) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 13.25, weight: .regular))
                                .foregroundStyle(.primary)
                                .opacity(isActive ? 1 : 0)
                                .frame(width: 14)

                            Text(account.displayLabel)
                                .font(.system(size: 15.25, weight: .regular))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            Spacer(minLength: 4)

                            Text(account.plan.displayName.uppercased())
                                .font(.system(size: 9.5, weight: .regular))
                                .tracking(0.35)
                                .foregroundStyle(account.provider.menuAccentColor.opacity(0.96))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background {
                                    Capsule(style: .continuous)
                                        .fill(account.provider.menuAccentColor.opacity(0.12))
                                }
                                .overlay {
                                    Capsule(style: .continuous)
                                        .strokeBorder(
                                            account.provider.menuAccentColor.opacity(0.22),
                                            lineWidth: 0.6
                                        )
                                }

                            if isRefreshing {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.secondary)
                            }
                        }
                        .padding(.vertical, 3)
                        .padding(.horizontal, 3)
                        .contentShape(Rectangle())
                        .background(
                            MenuRowBackground(
                                isHighlighted: titleHovering && !isDragging,
                                cornerRadius: 5
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .onHover { titleHovering = $0 }
                    .accessibilityLabel(titleText)
                    .accessibilityValue(isActive ? appLocalized("card.active") : "")

                    if canReorder {
                        reorderGrip
                    }
                }

            }
            usageRowsSection

            if account.provider != .gemini {
                Text(
                    Self.usageStatusText(
                        usage: account.usage,
                        awaitingUpdate: errorMessage != nil || isRefreshing, locale: locale)
                )
                .font(.system(size: 10.75, weight: .regular))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 21)
            }

            if showsResetsRow {
                if canConsumeReset {
                    Button {
                        requestResetConfirmation()
                    } label: {
                        HStack(spacing: 7) {
                            Text(resetsText)
                            Spacer(minLength: 6)
                            if isResetting {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.primary)
                            } else {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .regular))
                                    .opacity(0.72)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 5)
                        .padding(.leading, 21)
                        .padding(.trailing, 9)
                        .contentShape(Rectangle())
                        .background(
                            MenuRowBackground(
                                isHighlighted: resetsHovering && !isDragging,
                                restingOpacity: 0.045
                            )
                        )
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13.75, weight: .regular))
                    .foregroundStyle(.primary)
                    .onHover { resetsHovering = $0 }
                    .disabled(isResetting)
                    .accessibilityHint(appLocalized("card.reset.confirm.hint"))
                } else {
                    Text(resetsText)
                        .font(.system(size: 13.75, weight: .regular))
                        .foregroundStyle(Color.primary.opacity(resetsTextOpacity))
                        .padding(.leading, 21)
                }
            }

            // Google keeps its concise pending status visible and its full explanation in details.
            // Other providers retain the existing recovery warning and interaction behavior.
            if let errorMessage, account.provider != .gemini {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.75, weight: .regular))
                    .foregroundStyle(Color.orange.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
                    .help(errorMessage)
                    .padding(.leading, 21)
            }
        }
        .padding(.vertical, 8.5)
        .padding(.horizontal, 3)
        .background {
            if isDragging {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.065))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                account.provider.menuAccentColor.opacity(0.55),
                                lineWidth: 1
                            )
                    }
            }
        }
        .shadow(
            color: isDragging ? Color.black.opacity(0.32) : .clear,
            radius: isDragging ? 6 : 0,
            y: isDragging ? 3 : 0
        )
        .onHover { cardHovering = $0 }
    }

    /// Describe the age/source of displayed quota instead of presenting retained data as current.
    /// Uses the persisted fetch timestamp and selected locale; missing timestamps remain unknown.
    /// A timestamp from today shows only its time, matching the rate-limit retry wording.
    static func usageStatusText(
        usage: Usage, awaitingUpdate: Bool, locale: Locale, now: Date = Date()
    ) -> String {
        guard let fetchedAt = usage.fetchedAt else { return appLocalized("card.usage.pending") }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = Calendar.current.isDate(fetchedAt, inSameDayAs: now) ? .none : .short
        formatter.timeStyle = .short
        let key = awaitingUpdate ? "card.usage.cached" : "card.usage.updated"
        return String(format: appLocalized(key), formatter.string(from: fetchedAt))
    }

    @ViewBuilder
    private var reorderGrip: some View {
        let grip = Image(systemName: "line.3.horizontal")
            .font(.system(size: 10.5, weight: .regular))
            .foregroundStyle(
                Color.secondary.opacity(gripHovering || isDragging ? 1 : (cardHovering ? 0.8 : 0.6))
            )
            .frame(width: 18, height: 22)
            .contentShape(Rectangle())
            .background(
                MenuRowBackground(isHighlighted: gripHovering || isDragging, cornerRadius: 5)
            )
            .onHover { gripHovering = $0 }
            .help(appLocalized("reorder.account_help"))
            .accessibilityHidden(true)

        if let onDragChanged, let onDragEnded {
            grip.gesture(
                DragGesture(
                    minimumDistance: 5,
                    coordinateSpace: .named(dragCoordinateSpace)
                )
                .onChanged(onDragChanged)
                .onEnded { _ in onDragEnded() }
            )
        } else {
            grip
        }
    }

    /// Render usage and full inline metadata when the menu already owns the account disclosure.
    /// Only legacy callers with explicit reorder callbacks attach a usage drag; the menu supplies none.
    @ViewBuilder
    private var usageRowsSection: some View {
        let rows = VStack(alignment: .leading, spacing: 5) {
            if account.provider == .gemini {
                GoogleUsageView(
                    account: account, awaitingUpdate: errorMessage != nil || isRefreshing,
                    locale: locale, errorMessage: errorMessage, inlineDetails: !showsTitle)
            } else {
                UsageRow(
                    label: primaryWindowLabel,
                    window: account.usage.fiveHour,
                    locale: locale)
                if !showsTitle { windowDetails(account.usage.fiveHour) }
                UsageRow(
                    label: secondaryWindowLabel,
                    window: account.usage.sevenDay,
                    locale: locale)
                if !showsTitle { windowDetails(account.usage.sevenDay) }
            }
        }
        .padding(.leading, 21)
        .contentShape(Rectangle())

        if canReorder, let onDragChanged, let onDragEnded {
            rows.gesture(
                DragGesture(
                    minimumDistance: 5,
                    coordinateSpace: .named(dragCoordinateSpace)
                )
                .onChanged(onDragChanged)
                .onEnded { _ in onDragEnded() }
            )
        } else {
            rows
        }
    }

    /// Complete percentages and reset timestamp for the expanded account; unknowns remain unknown.
    private func windowDetails(_ window: UsageWindow) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if window.isNotLimited {
                Text(appLocalized("card.window.no_limit"))
            } else {
                Text(GoogleUsageView.percentageText(window))
                Text(
                    String(
                        format: appLocalized("google.reset_at"),
                        GoogleQuotaRows.resetText(window.resetsAt, locale: locale)))
            }
        }
        .font(.system(size: 10.75)).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var primaryWindowLabel: String {
        switch account.provider {
        case .gemini:
            if AntigravityUsageStore.isAntigravityAccountID(account.accountID) {
                return appLocalized("card.window.5h")
            }
            return appLocalized("card.window.gemini_pro")
        case .codex, .claude:
            return appLocalized("card.window.5h")
        }
    }

    private var secondaryWindowLabel: String {
        switch account.provider {
        case .gemini:
            if AntigravityUsageStore.isAntigravityAccountID(account.accountID) {
                return appLocalized("card.window.7d")
            }
            return appLocalized("card.window.gemini_flash")
        case .codex, .claude:
            return appLocalized("card.window.7d")
        }
    }

    private var showsResetsRow: Bool {
        account.provider != .gemini
    }

    private var titleText: String {
        "\(account.displayLabel) (\(account.plan.displayName))"
    }

    private var resetsText: String {
        guard let n = account.usage.resetsAvailable else {
            return appLocalized("card.resets_unavailable")
        }
        if n == 1 { return appLocalized("card.resets_available.one") }
        return String(format: appLocalized("card.resets_available"), n)
    }

    private var resetsTextOpacity: Double {
        guard let resets = account.usage.resetsAvailable else { return 0.48 }
        return resets > 0 ? 0.88 : 0.50
    }

    private var canConsumeReset: Bool {
        account.provider == .codex && (account.usage.resetsAvailable ?? 0) > 0
    }

    /// Present confirmation after the menu-button action returns, then mutate only
    /// when AppKit reports the destructive button response.
    ///
    /// This deliberately avoids SwiftUI `.alert` because `MenuBarExtra` content is
    /// transient and can otherwise leave an orphaned presentation mask on dismissal.
    private func requestResetConfirmation() {
        Task { @MainActor in
            await Task.yield()
            guard ResetCreditAlertPresenter.confirmReset(accountTitle: titleText) else {
                return
            }
            await performReset()
        }
    }

    /// Execute only after the destructive confirmation button is pressed.
    ///
    /// The method passes the nearest-expiring credit when available, maps every
    /// provider outcome to a localized result, and never infers success from errors.
    @MainActor
    private func performReset() async {
        do {
            let creditID = account.usage.resetCredits?.first?.id
            let outcome = try await onConsumeReset(creditID)
            switch outcome {
            case .reset:
                ResetCreditAlertPresenter.showResult(
                    title: appLocalized("card.reset.success.title"),
                    message: appLocalized("card.reset.success.message"),
                    style: .informational
                )
            case .alreadyRedeemed:
                ResetCreditAlertPresenter.showResult(
                    title: appLocalized("card.reset.success.title"),
                    message: appLocalized("card.reset.already_redeemed"),
                    style: .informational
                )
            case .nothingToReset:
                ResetCreditAlertPresenter.showResult(
                    title: appLocalized("card.reset.not_used.title"),
                    message: appLocalized("card.reset.nothing_to_reset"),
                    style: .warning
                )
            case .noCredit:
                ResetCreditAlertPresenter.showResult(
                    title: appLocalized("card.reset.not_used.title"),
                    message: appLocalized("card.reset.no_credit"),
                    style: .warning
                )
            case .wrongProvider:
                ResetCreditAlertPresenter.showResult(
                    title: appLocalized("card.reset.error.title"),
                    message: appLocalized("card.reset.wrong_provider"),
                    style: .critical
                )
            }
        } catch {
            ResetCreditAlertPresenter.showResult(
                title: appLocalized("card.reset.error.title"),
                message: String(
                    format: appLocalized("card.reset.error.message"),
                    (error as? CodexAuthError)?.displayMessage ?? error.localizedDescription
                ),
                style: .critical
            )
        }
    }
}
