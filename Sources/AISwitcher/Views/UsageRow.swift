import SwiftUI

/// A single labelled usage row: "5h" / "7d" label, a segmented progress bar,
/// the percentage, and the reset date — laid out to match the reference UI.
struct UsageRow: View {
    let label: String
    let window: UsageWindow
    let locale: Locale

    var body: some View {
        MenuQuotaRow(label: label, window: window, locale: locale)
    }

}

/// Compact block-based meter that keeps exact partial-segment progress.
///
/// - `fraction`: Remaining quota in the normalized 0...1 range, or `nil` when
///   the provider value is unavailable.
/// - `fillColor`: Semantic quota color selected by the caller.
///
/// Unknown and unfilled segments retain a neutral track. Partial leading and
/// trailing blocks prevent small nonzero values from being visually rounded to
/// either zero or a complete segment.
struct SegmentedUsageBar: View {
    let fraction: Double?
    let fillColor: Color

    static let segmentCount = 14
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<Self.segmentCount, id: \.self) { index in
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Color.primary.opacity(scheme == .dark ? 0.22 : 0.14))

                        if Self.segmentFill(fraction: fraction, at: index) > 0 {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(fillColor)
                                .frame(
                                    width: geometry.size.width
                                        * Self.segmentFill(fraction: fraction, at: index)
                                )
                        }
                    }
                }
            }
        }
    }

    /// Return the exact 0...1 fill amount for one segment.
    ///
    /// - Parameters:
    ///   - fraction: Normalized remaining capacity; nil/nonfinite values leave the track empty.
    ///   - index: Zero-based segment position from the leading edge.
    /// - Returns: A clamped fraction for that segment. Unknown values return zero.
    static func segmentFill(fraction: Double?, at index: Int) -> Double {
        guard let fraction, fraction.isFinite, (0..<segmentCount).contains(index) else { return 0 }
        let scaledFraction = min(1, max(0, fraction)) * Double(segmentCount)
        return min(1, max(0, scaledFraction - Double(index)))
    }
}

extension RemainingQuotaLevel {
    /// Color used for filled progress segments at this quota level.
    var color: Color {
        switch self {
        case .unavailable:
            return Color.white.opacity(0.36)
        case .critical:
            return Color(red: 1.00, green: 0.31, blue: 0.34)
        case .warning:
            return Color(red: 0.98, green: 0.73, blue: 0.22)
        case .healthy:
            return Color(red: 0.30, green: 0.82, blue: 0.45)
        }
    }

    /// Keep unknown percentages neutral while matching known text to the meter.
    fileprivate var valueColor: Color {
        switch self {
        case .unavailable: return Color.white.opacity(0.72)
        case .critical, .warning, .healthy: return color
        }
    }
}
