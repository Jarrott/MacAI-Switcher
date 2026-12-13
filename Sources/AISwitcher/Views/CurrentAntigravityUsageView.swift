import SwiftUI

/// A read-only official CLI observation, separate from managed-account cards.
/// Identity remains unconfirmed for every sample; this component cannot import or switch accounts.
struct CurrentAntigravityUsageView: View {
    let state: CurrentAntigravityUsage
    let locale: Locale
    @Environment(\.menuPanelContentWidth) private var width
    @State private var detailsExpanded = false
    @Environment(\.googleQuotaDetailsExpandedForPreview) private var previewExpansion

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "terminal").font(.system(size: 14))
                VStack(alignment: .leading, spacing: 4) {
                    Text(appLocalized("google.current.compact_title")).font(
                        .system(size: 13, weight: .medium))
                    Text(appLocalized("google.current.compact_unbound"))
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .accessibilityLabel(appLocalized("google.current.unbound"))
                }
                Spacer(minLength: 2)
                if state.isRefreshing { ProgressView().controlSize(.small) }
            }
            Text(appLocalized("menu.remaining")).font(.system(size: 11.5)).foregroundStyle(
                .secondary)
            if let report = state.report {
                GoogleQuotaRows(
                    quotas: report.quotas, locale: locale, showsResetTimes: false,
                    sideBySide: width >= 520)
            }
            if let error = state.error {
                Label(error.displayMessage, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            TimelineView(.periodic(from: .now, by: 60)) { context in
                Text(Self.summaryText(state: state, locale: locale, now: context.date))
                    .accessibilityLabel(
                        Self.statusText(state: state, locale: locale, now: context.date))
            }
            DisclosureGroup(isExpanded: previewExpansion.map { .constant($0) } ?? $detailsExpanded)
            {
                VStack(alignment: .leading, spacing: 5) {
                    Text(appLocalized("google.source.cli"))
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(Self.statusText(state: state, locale: locale, now: context.date))
                    }
                    if let report = state.report {
                        GoogleQuotaResetDetails(quotas: report.quotas, locale: locale)
                    }
                    if let error = state.error {
                        Text(error.displayMessage).foregroundStyle(.orange)
                    }
                    Text(appLocalized("google.current.context"))
                }
                .padding(.top, 4)
            } label: {
                Text(appLocalized("google.details"))
            }
            .tint(.accentColor)
            .accessibilityIdentifier("google.current.details")
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(MenuCardSurface())

    }

    /// Compact source/sample status. Full sample date and reset dates remain in the disclosure;
    /// missing, failed, old or future samples still explicitly say awaiting update.
    static func summaryText(state: CurrentAntigravityUsage, locale: Locale, now: Date) -> String {
        guard let report = state.report else {
            return appLocalized("google.source.cli") + " · " + appLocalized("card.usage.pending")
        }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeStyle = .short
        let key =
            state.isAwaitingUpdate(at: now)
            ? "google.current.stale_short" : "google.current.sample_short"
        return String(format: appLocalized(key), formatter.string(from: report.sampledAt))
    }

    /// Label sample time independently from per-window resets. Failures and age cannot re-stamp it.
    /// The supplied clock/locale keeps event-path verification deterministic and bilingual.
    static func statusText(state: CurrentAntigravityUsage, locale: Locale, now: Date) -> String {
        guard let report = state.report else { return appLocalized("card.usage.pending") }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateStyle = .short
        formatter.timeStyle = .medium
        let key =
            state.isAwaitingUpdate(at: now) ? "google.current.cached" : "google.current.sampled"
        return String(format: appLocalized(key), formatter.string(from: report.sampledAt))
    }
}
