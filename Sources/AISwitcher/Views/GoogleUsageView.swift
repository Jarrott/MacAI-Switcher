import AppKit
import SwiftUI

/// Google-only quota display; shared Codex/Claude meters retain their existing semantics.
/// Renders explicit pool/window labels, complementary percentages, source and sample age.
/// Links open official documentation only on user action; rendering performs no refresh.
struct GoogleUsageView: View {
    let account: Account
    let awaitingUpdate: Bool
    let locale: Locale
    var errorMessage: String? = nil
    /// Compact rows keep every quota bucket but use the enclosing account's one detail target.
    var showsDetails = true
    /// The menu already owns a UUID disclosure; show all metadata without nesting another action.
    var inlineDetails = false
    @State private var detailsExpanded = false
    @Environment(\.googleQuotaDetailsExpandedForPreview) private var previewExpansion

    private var isAntigravity: Bool {
        AntigravityUsageStore.isAntigravityAccountID(account.accountID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if showsDetails {
                Text(appLocalized(isAntigravity ? "google.product.agy" : "google.product.gemini"))
                    .font(.system(size: 12.5)).foregroundStyle(.primary)
            }
            if isAntigravity {
                let quotas = account.usage.googleQuotas ?? []
                // Compact cards sit under the list's "Percentages show remaining quota" header.
                if showsDetails {
                    Text(appLocalized("menu.remaining")).foregroundStyle(.secondary)
                }
                GoogleQuotaRows(quotas: quotas, locale: locale, showsResetTimes: false)
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let pending =
                        awaitingUpdate || account.usage.isGoogleUsageStale(at: context.date)
                    Text(appLocalized(pending ? "google.saved.pending" : "google.saved.confirmed"))
                }
            } else {
                Text(appLocalized("google.gemini.compact_unavailable"))
            }
            if showsDetails {
                if inlineDetails {
                    fullDetails
                } else {
                    DisclosureGroup(
                        isExpanded: previewExpansion.map { .constant($0) } ?? $detailsExpanded
                    ) {
                        fullDetails
                    } label: {
                        Text(appLocalized("google.details"))
                    }
                    .tint(.primary)

                    .accessibilityIdentifier("google.saved.details")
                }
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Full source, actual sample, resets and error metadata. Rendering performs no fetch or mutation.
    /// The outer menu detail uses this inline; standalone cards keep their native disclosure.
    private var fullDetails: some View {
        VStack(alignment: .leading, spacing: 5) {
            if isAntigravity {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text(
                        Self.statusText(
                            usage: account.usage, awaitingUpdate: awaitingUpdate,
                            locale: locale, now: context.date))
                }
                GoogleQuotaResetDetails(quotas: account.usage.googleQuotas ?? [], locale: locale)
                officialGuide("https://antigravity.google/docs/cli/commands/usage/")
            } else {
                Text(appLocalized("google.error.subscriptionUnavailable"))
                Text(appLocalized("google.gemini.manual"))
                officialGuide(
                    "https://geminicli.com/docs/resources/quota-and-pricing/#check-usage-and-limits"
                )
            }
            if let errorMessage { Text(errorMessage).foregroundStyle(.orange) }
        }
        .padding(.top, 4)
    }

    /// Complementary rounded values total 100 while unknown values remain unknown.
    /// This text is tested independently from SwiftUI rendering and accessibility uses the same string.
    static func percentageText(_ window: UsageWindow) -> String {
        let remaining = window.remainingPercent
        let usedText = remaining.map { "\(100 - $0)%" } ?? "--%"
        return String(
            format: appLocalized("google.used_remaining"), usedText, window.remainingPercentText)
    }

    /// Describe recorded success separately from reset time; legacy hook time is explicitly unverified.
    static func statusText(usage: Usage, awaitingUpdate: Bool, locale: Locale, now: Date) -> String
    {
        let source: String
        switch usage.googleSource {
        case .antigravityCLI: source = appLocalized("google.source.cli")
        case .antigravityStatusLine: source = appLocalized("google.source.statusline")
        case .legacyStatusLine, .none: source = appLocalized("google.source.legacy")
        }
        let stale = awaitingUpdate || usage.isGoogleUsageStale(at: now)
        return source + " · "
            + AccountCardView.usageStatusText(
                usage: usage,
                awaitingUpdate: stale, locale: locale)
    }

    /// Open a fixed official documentation URL only after a deliberate user action.
    /// Plain SwiftUI buttons also render in the noninteractive ImageRenderer verification path.
    private func officialGuide(_ address: String) -> some View {
        Button(appLocalized("google.official_usage")) {
            if let url = URL(string: address) { NSWorkspace.shared.open(url) }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.blue)
    }

}
