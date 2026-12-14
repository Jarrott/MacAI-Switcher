import SwiftUI

/// One shared quota format: window, 14 precise blocks, right-aligned percentage, then short reset.
/// Constrained cells move only the date down first; extremely narrow cells retain a full-width bar.
struct MenuQuotaRow: View {
    let label: String
    let window: UsageWindow
    let locale: Locale
    var showsReset = true
    @Environment(\.colorScheme) private var scheme

    @State private var availableWidth: CGFloat = 0

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            if window.isNotLimited {
                // Confirmed absence of this limit: no empty meter that would read as missing data.
                HStack(spacing: 7) {
                    title
                    Text(appLocalized("card.window.no_limit")).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            } else if availableWidth >= 194 {
                HStack(spacing: 7) {
                    title
                    meter.frame(maxWidth: .infinity)
                    percentage
                    if showsReset && availableWidth >= 243 {
                        Text(resetText).frame(width: 42, alignment: .trailing)
                    }
                }
            } else {
                HStack {
                    Text(label).fixedSize()
                    Spacer(minLength: 4)
                    percentage
                }
                meter
            }
            if showsReset && availableWidth < 243 && !window.isNotLimited {
                Text(resetText).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12.5)).foregroundStyle(.primary)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            availableWidth = $0
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(
            window.isNotLimited
                ? appLocalized("card.window.no_limit")
                : appLocalized("menu.remaining") + " " + window.remainingPercentText
                    + (showsReset ? ", " + resetText : ""))
    }
    private var title: some View { Text(label).lineLimit(1).frame(width: 38, alignment: .leading) }
    private var percentage: some View {
        Text(window.remainingPercentText).monospacedDigit().fontWeight(.medium)
            .foregroundStyle(MenuPalette.quota(window.remainingQuotaLevel, scheme: scheme))
            .frame(width: 38, alignment: .trailing).fixedSize()
            .help(appLocalized("menu.remaining") + " " + window.remainingPercentText)
    }
    private var meter: some View {
        SegmentedUsageBar(
            fraction: window.remainingFraction,
            fillColor: MenuPalette.quota(window.remainingQuotaLevel, scheme: scheme)
        )
        .frame(height: 7)
    }
    private var resetText: String { Self.resetText(window.resetsAt, locale: locale) }

    /// Short reset label. A reset within the next 24 hours shows its 24-hour clock time
    /// (a five-hour window usually resets today, so a date alone carries no information);
    /// later or already-passed resets keep the localized short date. Unknown stays `--`.
    static func resetText(_ date: Date?, locale: Locale, now: Date = Date()) -> String {
        guard let date else { return "--" }
        let formatter = DateFormatter()
        formatter.locale = locale
        let interval = date.timeIntervalSince(now)
        if interval > 0, interval <= 86_400 {
            formatter.setLocalizedDateFormatFromTemplate("Hm")
        } else if locale.language.languageCode?.identifier == "zh" {
            formatter.setLocalizedDateFormatFromTemplate("Md")
        } else {
            formatter.dateFormat = "d MMM"
        }
        return formatter.string(from: date)
    }
}
