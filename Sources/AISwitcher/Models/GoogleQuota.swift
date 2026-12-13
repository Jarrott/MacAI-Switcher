import Foundation

/// Explicit Google product sources. Legacy hook timestamps are retained but cannot prove freshness.
enum GoogleUsageSource: String, Codable, Sendable {
    case antigravityCLI
    case antigravityStatusLine
    case legacyStatusLine
}

/// One official model pool/window. IDs are kept separate; no cross-pool minimum is computed.
struct GoogleQuota: Codable, Equatable, Identifiable, Sendable {
    enum Pool: String, Codable, Sendable { case gemini, thirdParty }
    enum Window: String, Codable, Sendable {
        case fiveHour = "5h"
        case weekly
    }

    let id: String
    let pool: Pool
    let window: Window
    let remainingFraction: Double
    let resetsAt: Date?

    var usageWindow: UsageWindow {
        UsageWindow(usedFraction: 1 - remainingFraction, resetsAt: resetsAt)
    }

    /// Only documented/observed official bucket IDs establish a pool and window.
    /// Reset distance never establishes duration. Unknown IDs are intentionally unsupported.
    static func identity(_ id: String) -> (Pool, Window)? {
        switch id {
        case "gemini-5h": return (.gemini, .fiveHour)
        case "gemini-weekly": return (.gemini, .weekly)
        case "3p-5h": return (.thirdParty, .fiveHour)
        case "3p-weekly": return (.thirdParty, .weekly)
        default: return nil
        }
    }
}

extension Usage {
    /// Local freshness policy (15 minutes), independent of provider reset windows.
    /// Missing, legacy, future, or old sample times always require an update.
    func isGoogleUsageStale(at now: Date = Date()) -> Bool {
        guard googleSource == .antigravityCLI || googleSource == .antigravityStatusLine,
            let fetchedAt, fetchedAt <= now
        else { return true }
        return now.timeIntervalSince(fetchedAt) > 900
    }
}
