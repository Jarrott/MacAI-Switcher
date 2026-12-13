import SwiftUI

private struct GoogleQuotaDisclosurePreviewKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

extension EnvironmentValues {
    /// Optional read-only disclosure state for deterministic native previews. Production leaves
    /// this nil, so each standard DisclosureGroup owns its keyboard/pointer interaction state.
    var googleQuotaDetailsExpandedForPreview: Bool? {
        get { self[GoogleQuotaDisclosurePreviewKey.self] }
        set { self[GoogleQuotaDisclosurePreviewKey.self] = newValue }
    }
}

/// Shared Google-only pool rows. Values and windows come directly from validated official buckets.
/// Rendering has no query, account or persistence side effects.
struct GoogleQuotaRows: View {
    let quotas: [GoogleQuota]
    let locale: Locale
    var showsResetTimes = true
    var sideBySide = false

    var body: some View {
        if sideBySide {
            HStack(alignment: .top, spacing: 18) {
                pool(.gemini)
                pool(.thirdParty)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                pool(.gemini)
                pool(.thirdParty)
            }
        }
    }

    @ViewBuilder private func pool(_ pool: GoogleQuota.Pool) -> some View {
        let rows = quotas.filter { $0.pool == pool }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                Text(
                    appLocalized(pool == .gemini ? "google.pool.gemini" : "google.pool.third_party")
                )
                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                ForEach(rows) { quota in quotaRow(quota) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// One named window and explicitly remaining meter. Reset dates may be deferred to the
    /// enclosing disclosure; no values or model/window identities are dropped from the default rows.
    private func quotaRow(_ quota: GoogleQuota) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            MenuQuotaRow(
                label: appLocalized(
                    quota.window == .fiveHour ? "card.window.5h" : "card.window.7d"),
                window: quota.usageWindow, locale: locale, showsReset: true
            )
            .accessibilityLabel(appLocalized("google.remaining_meter"))
            if showsResetTimes {
                Text(
                    String(
                        format: appLocalized("google.reset_at"),
                        Self.resetText(quota.resetsAt, locale: locale))
                )
                .foregroundStyle(.secondary)
            }
        }
    }

    /// Format an optional reset timestamp in the selected UI locale; unknown stays a placeholder.
    static func resetText(_ date: Date?, locale: Locale) -> String {
        guard let date else { return "--" }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

/// Full reset metadata for an expanded disclosure; pool/window labels prevent attribution ambiguity.
struct GoogleQuotaResetDetails: View {
    let quotas: [GoogleQuota]
    let locale: Locale

    var body: some View {
        ForEach(quotas) { quota in
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    appLocalized(
                        quota.pool == .gemini ? "google.pool.gemini" : "google.pool.third_party")
                        + " · "
                        + appLocalized(
                            quota.window == .fiveHour ? "card.window.5h" : "card.window.7d"))
                Text(GoogleUsageView.percentageText(quota.usageWindow))
                Text(
                    String(
                        format: appLocalized("google.reset_at"),
                        GoogleQuotaRows.resetText(quota.resetsAt, locale: locale)))
            }
        }
    }
}
